import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public enum PixivError: LocalizedError, Equatable {
  case unexpectedResponse
  case invalidURL
  case authenticationRequired
  case loginRejected
  case oauthClientRejected
  case refreshRejected
  case sessionExpired
  case forbidden
  case unavailable
  case missingPages
  case http(Int)

  public var errorDescription: String? {
    switch self {
    case .unexpectedResponse: "Pixiv 返回了无法读取的数据。"
    case .invalidURL: "Pixiv 返回的链接无效。"
    case .authenticationRequired: "请登录 Pixiv 后重试。"
    case .loginRejected: "Pixiv 拒绝了登录请求，请检查配置或重新登录。"
    case .oauthClientRejected: "Pixiv 拒绝了客户端配置。请核对原账号使用的客户端 ID、密钥和哈希盐。"
    case .refreshRejected: "Pixiv 未接受这份刷新令牌。令牌可能已轮换、已失效，或来自另一套客户端配置。"
    case .sessionExpired: "Pixiv 登录已过期，请重新登录。"
    case .forbidden: "Pixiv 拒绝了该请求，请稍后重试或登录后再试。"
    case .unavailable: "该作品已不可用，或超出了当前的内容范围。"
    case .missingPages: "部分作品图片暂时无法获取。"
    case .http(let status): "Pixiv 请求失败（HTTP \(status)）。"
    }
  }
}

public struct PixivAccess: Sendable {
  public let token: String
  public let clientTime: String
  public let clientHash: String

  public init(token: String, clientTime: String, clientHash: String) {
    self.token = token
    self.clientTime = clientTime
    self.clientHash = clientHash
  }
}

public struct PixivClient: Sendable {
  static let appHost = "app-api.pixiv.net"
  private static let webHost = "www.pixiv.net"
  private static let oauthHost = "oauth.secure.pixiv.net"
  private static let defaultSession: URLSession = {
    let config = URLSessionConfiguration.ephemeral
    config.httpShouldSetCookies = false
    config.httpCookieStorage = nil
    config.timeoutIntervalForRequest = 20
    config.timeoutIntervalForResource = 60
    return URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
  }()

  private let transport: @Sendable (URLRequest) async throws -> (Data, URLResponse)

  public init() {
    self.init(transport: { try await Self.defaultSession.data(for: $0) })
  }

  init(transport: @escaping @Sendable (URLRequest) async throws -> (Data, URLResponse)) {
    self.transport = transport
  }

  public func feed(
    _ feed: ArtworkFeed,
    cursor: PageCursor? = nil,
    access: PixivAccess? = nil
  ) async throws -> ArtworkBatch {
    let rating: SearchOptions.Rating
    if case .search(_, _, let options) = feed { rating = options.rating ?? .safeOnly }
    else { rating = .safeOnly }
    if rating != .safeOnly {
      guard let access, !access.token.isEmpty else { throw PixivError.authenticationRequired }
    }
    if access == nil {
      switch feed {
      case .ranking(let mode, let category, let date):
        return try await webRanking(mode, category: category, date: date, cursor: cursor)
      case .search(let word, let category, let options):
        guard options.sort != .popularPreview else { throw PixivError.authenticationRequired }
        return try await webSearch(word, options: options.using(category: category), cursor: cursor)
      case .latest, .bookmarks, .creator, .following, .related:
        throw PixivError.authenticationRequired
      case .recommendations:
        break
      }
    }

    let (path, parameters) = appFeed(feed, signedIn: access != nil)
    let url = try appPageURL(path: path, parameters: parameters, cursor: cursor)
    let result: AppFeedResponse = try await decode(fetch(request(url, access: access)))
    let items = result.illusts.compactMap { work -> Artwork? in
      switch rating {
      case .safeOnly: return work.artwork
      case .includeR18: return work.artwork ?? work.restrictedRankingArtwork
      case .r18Only: return work.restrictedRankingArtwork
      }
    }
    let batch = ArtworkBatch(items: items, next: nextAppPage(result.nextURL, after: url))
    if case .search(_, _, let options) = feed, options.hideBookmarked {
      return batch.filtering { !$0.isBookmarked }
    }
    return batch
  }

  /// Provider search pages can contain no works in the chosen client-side rating
  /// or local filters even when a later page has matches. Look ahead a bounded
  /// number of authenticated pages and leave a real continuation if needed.
  public func eligibleSearch(
    _ keyword: String, options: SearchOptions, cursor: PageCursor? = nil,
    access: PixivAccess?, filter: ContentFilter,
    mayContinue: @MainActor @Sendable () -> Bool = { true }
  ) async throws -> ArtworkBatch {
    guard let access, !access.token.isEmpty else { throw PixivError.authenticationRequired }
    guard let rating = options.rating, rating != .safeOnly else { throw PixivError.invalidURL }
    let source = ArtworkFeed.search(keyword, options: options)
    var next = cursor
    var seen = Set<PageCursor>()
    if let cursor { seen.insert(cursor) }
    for _ in 0..<4 {
      try Task.checkCancellation()
      guard await mayContinue() else { throw CancellationError() }
      let page = try await feed(source, cursor: next, access: access)
      try Task.checkCancellation()
      guard await mayContinue() else { throw CancellationError() }
      let matches = page.items.filter { filter.allows($0) }
      next = page.next.flatMap { seen.insert($0).inserted ? $0 : nil }
      if !matches.isEmpty || next == nil {
        return ArtworkBatch(items: matches, next: next)
      }
    }
    return ArtworkBatch(items: [], next: next)
  }

  /// Dedicated, authenticated ranking. Normal feeds and guest Web fallbacks stay unchanged.
  public func restrictedRanking(
    _ mode: RestrictedRanking, cursor: PageCursor? = nil, access: PixivAccess?
  ) async throws -> ArtworkBatch {
    guard let access, !access.token.isEmpty else { throw PixivError.authenticationRequired }
    let path = "/v1/illust/ranking"
    let url = try appPageURL(path: path, parameters: [("filter", "for_ios"), ("mode", mode.rawValue)], cursor: cursor)
    func matchesMode(_ url: URL) -> Bool {
      let modes = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
        .filter { $0.name == "mode" }.map(\.value) ?? []
      return modes.count == 1 && modes[0] == mode.rawValue
    }
    guard matchesMode(url) else { throw PixivError.invalidURL }
    let result: AppFeedResponse = try await decode(fetch(request(url, access: access)))
    let next = result.nextURL.flatMap { matchesMode($0) ? nextAppPage($0, after: url) : nil }
    return ArtworkBatch(items: result.illusts.compactMap(\.restrictedRankingArtwork), next: next)
  }

  func appPageURL(
    path: String, parameters: [(String, String)], cursor: PageCursor?
  ) throws -> URL {
    guard let cursor else { return Self.url(Self.appHost, path: path, parameters: parameters) }
    guard case .app(let next) = cursor,
      next.isSecure(on: Self.appHost), next.path == path
    else { throw PixivError.invalidURL }
    return next
  }

  func nextAppPage(_ next: URL?, after current: URL) -> PageCursor? {
    guard let next, next.isSecure(on: Self.appHost), next.path == current.path, next != current
    else { return nil }
    return .app(next)
  }

  public func artwork(id: Int64, access: PixivAccess? = nil) async throws -> Artwork {
    guard id > 0 else { throw PixivError.invalidURL }
    if let access {
      let url = Self.url(
        Self.appHost, path: "/v1/illust/detail",
        parameters: [("illust_id", String(id)), ("filter", "for_ios")])
      let result: AppDetailResponse = try await decode(fetch(request(url, access: access)))
      guard result.illust.id == id, let artwork = result.illust.artwork else {
        throw PixivError.unavailable
      }
      return artwork
    }

    let path = "/ajax/illust/\(id)"
    let detail: WebDetail = try await webBody(path, parameters: [("lang", "zh")])
    guard let artwork = detail.artwork(id: id) else { throw PixivError.unavailable }
    return artwork
  }

  /// Fetch only a work classified by its current authenticated provider response.
  /// Restricted viewing never falls back to a guest/Web metadata endpoint.
  public func eligibleArtwork(id: Int64, access: PixivAccess?) async throws -> Artwork {
    guard id > 0 else { throw PixivError.invalidURL }
    guard let access, !access.token.isEmpty else { throw PixivError.authenticationRequired }
    let url = Self.url(Self.appHost, path: "/v1/illust/detail",
                       parameters: [("illust_id", String(id)), ("filter", "for_ios")])
    let result: AppDetailResponse = try await decode(fetch(request(url, access: access)))
    guard result.illust.id == id,
          let item = result.illust.artwork ?? result.illust.restrictedRankingArtwork
    else { throw PixivError.unavailable }
    return item
  }

  public func pages(for artwork: Artwork) async throws -> [ArtworkPage] {
    guard artwork.pages.count < artwork.pageCount else { return artwork.pages }
    let pages: [WebPage] = try await webBody(
      "/ajax/illust/\(artwork.id)/pages", parameters: [("lang", "zh")]
    )
    let available = pages.compactMap(\.page)
    guard available.count == artwork.pageCount else { throw PixivError.missingPages }
    return available
  }

  public func image(at url: URL, route: PixivImageRoute = .official) async throws -> Data {
    var request = URLRequest(url: try route.destination(for: url))
    request.setValue("https://www.pixiv.net/", forHTTPHeaderField: "Referer")
    request.setValue("image/*", forHTTPHeaderField: "Accept")
    return try await fetch(request)
  }

  public func setBookmark(
    _ bookmarked: Bool, artworkID: Int64, visibility: WorkVisibility = .privateOnly,
    tags: [String] = [], access: PixivAccess
  ) async throws {
    try await writeBookmark(
      bookmarked, content: .artwork, id: artworkID, visibility: visibility,
      tags: tags, access: access)
  }

  public func exchange(
    _ grant: PixivGrant,
    configuration: PixivOAuthConfiguration,
    clientTime: String,
    clientHash: String
  ) async throws -> PixivTokens {
    var parameters = [
      ("client_id", configuration.clientID),
      ("client_secret", configuration.clientSecret),
      ("include_policy", "true"),
      ("get_secure_url", "true"),
    ]
    switch grant {
    case .code(let code, let verifier):
      parameters += [
        ("grant_type", "authorization_code"), ("code", code),
        ("code_verifier", verifier), ("redirect_uri", PixivOAuthConfiguration.redirectURI),
      ]
    case .refresh(let token):
      parameters += [("grant_type", "refresh_token"), ("refresh_token", token)]
    }

    var request = request(Self.url(Self.oauthHost, path: "/auth/token"))
    request.setValue(clientTime, forHTTPHeaderField: "X-Client-Time")
    request.setValue(clientHash, forHTTPHeaderField: "X-Client-Hash")
    Self.setForm(parameters, on: &request)
    let (data, response) = try await httpResponse(for: request)
    guard (200..<300).contains(response.statusCode) else {
      throw grant.rejection(status: response.statusCode, body: data)
    }
    let payload: PixivTokens = try decode(data)
    guard payload.expiresIn.isFinite, payload.expiresIn > 0 else {
      throw PixivError.unexpectedResponse
    }
    return payload
  }

  public func restoreAccount(
    _ account: ShaftAccountImport.Account, configuration: PixivOAuthConfiguration,
    clientTime: String, clientHash: String
  ) async throws -> (tokens: PixivTokens, user: PixivTokens.User) {
    let tokens = try await exchange(
      .refresh(account.refreshToken), configuration: configuration, clientTime: clientTime, clientHash: clientHash)
    if tokens.user != nil { return (tokens, try account.verifiedUser(in: tokens)) }

    struct SelfProfile: Decodable { let profile: PixivTokens.User }
    let access = PixivAccess(token: tokens.accessToken, clientTime: clientTime, clientHash: clientHash)
    let url = Self.url(Self.appHost, path: "/v1/user/me/state")
    let profile: SelfProfile
    do {
      profile = try await decode(fetch(request(url, access: access)))
    } catch {
      try Task.checkCancellation()
      throw ShaftAccountImportError.accountUnverified
    }
    return (tokens, try account.verifiedUser(profile.profile))
  }

  private func appFeed(_ feed: ArtworkFeed, signedIn: Bool) -> (String, [(String, String)]) {
    switch feed {
    case .recommendations:
      return signedIn
        ? ("/v1/illust/recommended", [("filter", "for_ios"), ("include_ranking_illusts", "false")])
        : ("/v1/walkthrough/illusts", [])
    case .latest(let category):
      return ("/v1/illust/new", [("filter", "for_ios"), ("content_type", category.rawValue)])
    case .ranking(let mode, let category, let date):
      let suffix = category == .manga ? "_manga" : ""
      return ("/v1/illust/ranking", rankingParameters(mode: mode.appMode + suffix, date: date))
    case .search(let word, let category, let options):
      return (
        options.appPath(novel: false),
        options.using(category: category).appParameters(word: word, novel: false)
      )
    case .bookmarks(let id, let isPrivate, let tag):
      var parameters = [
        ("filter", "for_ios"), ("user_id", String(id)),
        ("restrict", isPrivate ? "private" : "public"),
      ]
      if let tag { parameters.append(("tag", tag)) }
      return ("/v1/user/bookmarks/illust", parameters)
    case .creator(let id, let category):
      return (
        "/v1/user/illusts",
        [
          ("filter", "for_ios"), ("user_id", String(id)),
          ("type", category.rawValue),
        ]
      )
    case .following(let visibility):
      return ("/v2/illust/follow", [("restrict", visibility.rawValue)])
    case .related(let id):
      return ("/v2/illust/related", [("filter", "for_ios"), ("illust_id", String(id))])
    }
  }

  func rankingParameters(mode: String, date: String?) -> [(String, String)] {
    var parameters = [("filter", "for_ios"), ("mode", mode)]
    if let date { parameters.append(("date", date)) }
    return parameters
  }

  private func webRanking(
    _ mode: Ranking, category: ArtworkCategory, date: String?, cursor: PageCursor?
  ) async throws -> ArtworkBatch {
    let page = try webPage(cursor)
    var parameters = [
      ("format", "json"), ("mode", mode.rawValue),
      ("content", category.rawValue), ("p", String(page)),
    ]
    if let date { parameters.append(("date", date.replacingOccurrences(of: "-", with: ""))) }
    let url = Self.url(Self.webHost, path: "/ranking.php", parameters: parameters)
    let result: WebRanking = try await decode(fetch(request(url)))
    let next = result.next.flatMap { $0 > page ? PageCursor.web($0) : nil }
    return ArtworkBatch(items: result.contents.compactMap(\.artwork), next: next)
  }

  private func webSearch(
    _ word: String, options: SearchOptions, cursor: PageCursor?
  ) async throws -> ArtworkBatch {
    let page = try webPage(cursor)
    let result: WebSearch = try await webBody(
      "/ajax/search/artworks/\(Self.encode(options.taggedWord(word)))",
      parameters: options.webParameters(word: word, page: page, novel: false)
    )
    guard let results = result.results else { throw PixivError.unexpectedResponse }
    let lastPage = results.lastPage ?? (max(results.total, 1) - 1) / 60 + 1
    let next =
      results.data.isEmpty || page >= lastPage
      ? nil : PageCursor.web(page + 1)
    return ArtworkBatch(items: results.data.compactMap(\.artwork), next: next)
  }

  func webPage(_ cursor: PageCursor?) throws -> Int {
    guard let cursor else { return 1 }
    guard case .web(let page) = cursor, page > 0 else { throw PixivError.invalidURL }
    return page
  }

  func webBody<Body: Decodable>(
    _ path: String, parameters: [(String, String)]
  ) async throws -> Body {
    let url = Self.url(Self.webHost, path: path, parameters: parameters)
    let result: WebResponse<Body> = try await decode(fetch(request(url)))
    guard !result.error, let body = result.body else { throw PixivError.unavailable }
    return body
  }

  func request(_ url: URL, access: PixivAccess? = nil) -> URLRequest {
    var request = URLRequest(url: url)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("zh-CN,zh;q=0.9", forHTTPHeaderField: "Accept-Language")
    if url.host == Self.webHost {
      request.setValue("https://www.pixiv.net/", forHTTPHeaderField: "Referer")
    } else {
      request.setValue("PixShaft-iOS/0.1", forHTTPHeaderField: "User-Agent")
      request.setValue("ios", forHTTPHeaderField: "App-OS")
    }
    if let access {
      request.setValue("Bearer \(access.token)", forHTTPHeaderField: "Authorization")
      request.setValue(access.clientTime, forHTTPHeaderField: "X-Client-Time")
      request.setValue(access.clientHash, forHTTPHeaderField: "X-Client-Hash")
    }
    return request
  }

  func httpResponse(for request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let (data, response) = try await transport(request)
    guard let response = response as? HTTPURLResponse else { throw PixivError.unexpectedResponse }
    return (data, response)
  }

  func fetch(_ request: URLRequest) async throws -> Data {
    let (data, response) = try await httpResponse(for: request)
    switch response.statusCode {
    case 200..<300:
      return data
    case 401:
      throw PixivError.authenticationRequired
    case 403:
      throw PixivError.forbidden
    case 400 where request.url?.host == Self.appHost:
      struct ErrorResponse: Decodable {
        struct Body: Decodable { let message: String? }
        let error: Body
      }

      if let message = (try? JSONDecoder().decode(ErrorResponse.self, from: data))?
        .error.message, message.localizedCaseInsensitiveContains("OAuth")
      {
        throw PixivError.authenticationRequired
      }
      throw PixivError.http(response.statusCode)
    default:
      throw PixivError.http(response.statusCode)
    }
  }

  func decode<Value: Decodable>(_ data: Data) throws -> Value {
    do { return try JSONDecoder().decode(Value.self, from: data) } catch {
      throw PixivError.unexpectedResponse
    }
  }

  static func url(_ host: String, path: String, parameters: [(String, String)] = []) -> URL {
    var components = URLComponents()
    components.scheme = "https"
    components.host = host
    components.percentEncodedPath = path
    if !parameters.isEmpty { components.percentEncodedQuery = query(parameters) }
    return components.url!
  }

  static func setForm(_ parameters: [(String, String)], on request: inout URLRequest) {
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data(query(parameters).utf8)
  }

  private static func query(_ parameters: [(String, String)]) -> String {
    parameters.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
  }

  static func encode(_ value: String) -> String {
    let unreserved = CharacterSet(
      charactersIn:
        "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
    return value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
  }
}

final class RejectRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}
