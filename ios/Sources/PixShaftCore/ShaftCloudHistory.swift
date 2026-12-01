import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public struct ShaftHistoryQuery: Hashable, Sendable {
  public var kind: HistoryEntry.Kind
  public var search = ""

  public init(kind: HistoryEntry.Kind, search: String = "") {
    self.kind = kind
    self.search = search
  }

  fileprivate var type: String {
    switch kind {
    case .artwork: "illust,manga"
    case .novel: "novel"
    case .artist: "user"
    }
  }
}

public struct ShaftCloudHistory: Sendable {
  public enum Failure: LocalizedError, Equatable {
    case invalidRequest
    case incompatibleResponse
    case unauthorized
    case http(Int)

    public var errorDescription: String? {
      switch self {
      case .invalidRequest: "云端历史请求无效。"
      case .incompatibleResponse: "Shaft 服务返回的记录与当前账号或协议不符。"
      case .unauthorized: "Shaft 服务令牌无效或已过期，请更新连接。"
      case .http(let code): "Shaft 云端历史请求失败（HTTP \(code)）。"
      }
    }
  }

  public let endpoint: URL
  public let accountID: Int64
  private let token: String
  private let transport: PixivClient

  public init?(endpoint: String, accountID: Int64, token: String, transport: PixivClient = PixivClient()) {
    let secret = token.trimmingCharacters(in: .whitespacesAndNewlines)
    let tokenCharacters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~+/=")
    guard accountID > 0, !secret.isEmpty, secret.utf8.count <= 4096,
      secret.rangeOfCharacter(from: tokenCharacters.inverted) == nil,
      var parts = URLComponents(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
      parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
      parts.user == nil, parts.password == nil, parts.fragment == nil, parts.query == nil,
      (1...65_535).contains(parts.port ?? 443)
    else { return nil }
    parts.scheme = "https"
    parts.host = host.lowercased()
    if parts.port == 443 { parts.port = nil }
    while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
    guard let url = parts.url else { return nil }
    self.endpoint = url
    self.accountID = accountID
    self.token = secret
    self.transport = transport
  }

  public func page(_ query: ShaftHistoryQuery, cursor: PageCursor? = nil) async throws -> FeedBatch<HistoryEntry> {
    var parameters = [("type", query.type), ("limit", "30")]
    if !query.search.isEmpty { parameters.append(("q", query.search)) }
    let before: String?
    if let cursor {
      guard case .history(let owner, let source, let value) = cursor,
        owner == accountID, source == query, Self.validCursor(value) else { throw Failure.invalidRequest }
      before = value
      parameters.append(("before", value))
    } else {
      before = nil
    }
    let data = try await request("GET", parameters: parameters)
    let result: WirePage = try decode(data)
    guard result.uid == accountID else { throw Failure.incompatibleResponse }
    let next = result.nextCursor.flatMap {
      Self.validCursor($0) && $0 != before ? PageCursor.history(accountID, query, $0) : nil
    }
    return FeedBatch(items: result.items.compactMap(\.entry).filter { $0.kind == query.kind }, next: next)
  }

  public func report(_ entries: [HistoryEntry]) async throws {
    guard (1...50).contains(entries.count), entries.allSatisfy({ $0.targetID > 0 }) else {
      throw Failure.invalidRequest
    }
    let items = entries.map(WireReport.Entry.init)
    guard items.allSatisfy({ $0.viewed_at > 0 }) else { throw Failure.invalidRequest }
    let data = try await request("POST", body: JSONEncoder().encode(WireReport(items: items)))
    let acknowledgement: WireReport.Ack = try decode(data)
    guard acknowledgement.upserted >= 0, acknowledgement.total >= 0 else {
      throw Failure.incompatibleResponse
    }
  }

  public func delete(_ entry: HistoryEntry) async throws {
    guard entry.targetID > 0 else { throw Failure.invalidRequest }
    try await delete(path: "/\(WireType(entry).rawValue)/\(entry.targetID)")
  }

  public func clear() async throws {
    try await delete(path: "")
  }

  private func delete(path: String) async throws {
    let data = try await request("DELETE", path: path)
    let acknowledgement: DeleteAck = try decode(data)
    guard acknowledgement.ok else { throw Failure.incompatibleResponse }
  }

  private func decode<Value: Decodable>(_ data: Data) throws -> Value {
    do { return try JSONDecoder().decode(Value.self, from: data) }
    catch { throw Failure.incompatibleResponse }
  }

  private func request(
    _ method: String, path: String = "", parameters: [(String, String)] = [], body: Data? = nil
  ) async throws -> Data {
    guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
    else { throw Failure.invalidRequest }
    parts.percentEncodedPath += "/v1/history/\(accountID)" + path
    if !parameters.isEmpty {
      parts.queryItems = parameters.map { URLQueryItem(name: $0.0, value: $0.1) }
      parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }
    guard let url = parts.url else { throw Failure.invalidRequest }
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let body {
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    let (data, response) = try await transport.httpResponse(for: request)
    guard response.url == url else { throw Failure.incompatibleResponse }
    if response.statusCode == 401 || response.statusCode == 403 { throw Failure.unauthorized }
    guard (200..<300).contains(response.statusCode) else { throw Failure.http(response.statusCode) }
    return data
  }

  private static func validCursor(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 2048 && value.rangeOfCharacter(from: .controlCharacters) == nil
  }
}

private enum WireType: String {
  case illust, manga, novel, user

  init(_ entry: HistoryEntry) {
    switch entry.kind {
    case .artwork: self = entry.artworkKind == .manga ? .manga : .illust
    case .novel: self = .novel
    case .artist: self = .user
    }
  }

  var kind: HistoryEntry.Kind {
    switch self {
    case .illust, .manga: .artwork
    case .novel: .novel
    case .user: .artist
    }
  }
}

private struct WirePage: Decodable {
  struct Row: Decodable {
    struct Preview: Decodable {
      struct Images: Decodable {
        let medium: URL?
        let square_medium: URL?
      }
      let title: String?
      let name: String?
      let image_urls: Images?
      let profile_image_urls: Images?
    }

    let target_type: String
    let target_id: Int64
    let viewed_at: Int64
    let title: String?
    let name: String?
    let thumb_url: URL?
    var payload: Preview?

    enum CodingKeys: String, CodingKey {
      case target_type, target_id, viewed_at, title, name, thumb_url, payload
    }

    init(from decoder: Decoder) throws {
      let fields = try decoder.container(keyedBy: CodingKeys.self)
      target_type = try fields.decode(String.self, forKey: .target_type)
      target_id = try fields.decode(Int64.self, forKey: .target_id)
      viewed_at = try fields.decode(Int64.self, forKey: .viewed_at)
      title = try fields.decodeIfPresent(String.self, forKey: .title)
      name = try fields.decodeIfPresent(String.self, forKey: .name)
      thumb_url = try? fields.decodeIfPresent(URL.self, forKey: .thumb_url)
      payload = try? fields.decodeIfPresent(Preview.self, forKey: .payload)
    }

    var entry: HistoryEntry? {
      guard target_id > 0, viewed_at > 0, let type = WireType(rawValue: target_type) else { return nil }
      return HistoryEntry(
        kind: type.kind, targetID: target_id,
        title: [title, name, payload?.title, payload?.name].compactMap { $0 }.first { !$0.isEmpty } ?? "Pixiv \(target_id)",
        thumbnail: thumb_url?.pixivDisplayImage ?? payload?.image_urls?.square_medium?.pixivDisplayImage
          ?? payload?.image_urls?.medium?.pixivDisplayImage ?? payload?.profile_image_urls?.medium?.pixivDisplayImage,
        date: Date(timeIntervalSince1970: Double(viewed_at) / 1_000),
        artworkKind: type == .manga ? .manga : (type == .illust ? .illustration : nil))
    }
  }

  let uid: Int64
  let items: [Row]
  let nextCursor: String?
}

private struct WireReport: Encodable {
  struct Entry: Encodable {
    struct Preview: Encodable {
      let id: Int64
      let title: String?
      let name: String?
      let type: String?
      let image_urls: [String: URL]?
      let profile_image_urls: [String: URL]?
    }

    let target_type: String
    let target_id: Int64
    let payload: Preview
    let viewed_at: Int64

    init(_ entry: HistoryEntry) {
      let type = WireType(entry)
      target_id = entry.targetID
      target_type = type.rawValue
      let milliseconds = (entry.date.timeIntervalSince1970 * 1_000).rounded()
      viewed_at = Int64(exactly: milliseconds) ?? 0
      let images = entry.thumbnail?.pixivDisplayImage.map { ["medium": $0, "square_medium": $0] }
      payload = Preview(
        id: entry.targetID, title: type == .user ? nil : entry.title, name: type == .user ? entry.title : nil,
        type: entry.kind == .artwork ? entry.artworkKind?.rawValue ?? type.rawValue : nil,
        image_urls: type == .user ? nil : images, profile_image_urls: type == .user ? images : nil)
    }
  }

  struct Ack: Decodable {
    let upserted: Int
    let total: Int
  }

  let items: [Entry]
}

private struct DeleteAck: Decodable {
  let ok: Bool
}
