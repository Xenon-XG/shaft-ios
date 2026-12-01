import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public enum ShaftPlazaQuery: Hashable, Sendable {
  case timeline
  case author(Int64)
  case replies(Int64)
}

public struct ShaftPlazaPost: Decodable, Identifiable, Sendable {
  public let id: Int64
  public let uid: Int64
  public let displayName: String
  public let text: String
  public let title: String?
  public let createdAt: Int64
  public let replyTo: Int64?
  public let likeCount: Int
  public let replyCount: Int
  public let liked: Bool
  public let images: [ShaftPlazaImage]
  private let objectId: Int64?
  private let objectType: String?
  private let avatarUrl: URL?

  public var date: Date { Date(timeIntervalSince1970: Double(createdAt) / 1_000) }
  public var avatar: URL? { avatarUrl?.pixivDisplayImage }

  public var linkedWork: PixivWorkLink? {
    guard let objectId, objectId > 0 else { return nil }
    switch objectType {
    case "illust", "manga": return .artwork(objectId)
    case "novel": return .novel(objectId)
    case "user": return .artist(objectId)
    default: return nil
    }
  }

  fileprivate var valid: Bool { id > 0 && uid > 0 && likeCount >= 0 && replyCount >= 0 }
}

public struct ShaftPlazaImage: Decodable, Identifiable, Sendable {
  private struct Resource: Decodable {
    let type: String
    let url: String
    let expiresAt: Int64
  }

  public let mediaId: String
  public let contentType: String
  private let url: String
  private let expiresAt: Int64
  private let resourceList: [Resource]?

  public var id: String { mediaId }

  func downloadURL(at now: Date = .now) -> URL? {
    guard contentType.lowercased().hasPrefix("image/") else { return nil }
    if let medium = resourceList?.first(where: { $0.type == "medium" }),
      let preview = Self.validURL(medium.url, expiresAt: medium.expiresAt, now: now)
    {
      return preview
    }
    return Self.validURL(url, expiresAt: expiresAt, now: now)
  }

  private static func validURL(_ string: String, expiresAt: Int64, now: Date) -> URL? {
    guard Double(expiresAt) / 1_000 > now.timeIntervalSince1970,
      let url = URL(string: string), url.scheme?.lowercased() == "https",
      let host = url.host, !host.isEmpty, url.port == nil || url.port == 443,
      url.user == nil, url.password == nil, url.fragment == nil
    else { return nil }
    return url
  }
}

public struct ShaftPlaza: Sendable {
  public typealias Failure = ShaftServiceSession.Failure
  public static let officialEndpoint = "https://api.pixshaft.com"
  private static let posts = "/v1/plaza/posts"

  private let session: ShaftServiceSession
  private let cursorScope = UUID()
  public var endpoint: URL { session.endpoint }

  public init(session: ShaftServiceSession) { self.session = session }
  public func close() async { await session.close() }

  public func page(_ query: ShaftPlazaQuery, cursor: PageCursor? = nil) async throws -> FeedBatch<ShaftPlazaPost> {
    var parameters = [("limit", "20")]
    switch query {
    case .timeline: break
    case .author(let id):
      guard id > 0 else { throw Failure.invalidRequest }
      parameters.append(("author", String(id)))
    case .replies(let id):
      guard id > 0 else { throw Failure.invalidRequest }
      parameters.append(("replyTo", String(id)))
    }
    let before: Int64?
    if let cursor {
      guard case .plaza(let scope, let source, let value) = cursor,
        scope == cursorScope, source == query, value > 0 else { throw Failure.invalidRequest }
      before = value
      parameters.append(("before", String(value)))
    } else {
      before = nil
    }
    let data = try await session.request("GET", path: Self.posts, parameters: parameters)
    let response = try ShaftServiceSession.decode(Page.self, from: data)
    let items = response.items.filter { post in
      guard post.valid else { return false }
      switch query {
      case .timeline: return post.replyTo == nil
      case .author(let id): return post.uid == id && post.replyTo == nil
      case .replies(let id): return post.replyTo == id
      }
    }
    let next = response.nextBefore.flatMap { value -> PageCursor? in
      guard value > 0, before.map({ value < $0 }) ?? true else { return nil }
      return .plaza(cursorScope, query, value)
    }
    return FeedBatch(items: items, next: next)
  }

  public func post(_ id: Int64) async throws -> ShaftPlazaPost {
    try await requestPost("GET", id: id)
  }

  public func setLiked(_ liked: Bool, post id: Int64) async throws -> ShaftPlazaPost {
    let result = try await requestPost(liked ? "PUT" : "DELETE", id: id, suffix: "/like")
    guard result.liked == liked else { throw Failure.incompatibleResponse }
    return result
  }

  /// The URL carries its own temporary signature. Use a separate request without session headers.
  public static func attachment(
    _ image: ShaftPlazaImage, transport: PixivClient = PixivClient()
  ) async throws -> Data {
    guard let url = image.downloadURL() else { throw Failure.invalidRequest }
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    request.httpShouldHandleCookies = false
    request.setValue("image/*", forHTTPHeaderField: "Accept")
    let (data, response) = try await transport.httpResponse(for: request)
    guard response.url == url else { throw Failure.incompatibleResponse }
    guard response.statusCode == 200 else { throw Failure.http(response.statusCode) }
    guard response.mimeType?.lowercased().hasPrefix("image/") == true,
      (1...16_777_216).contains(data.count)
    else { throw Failure.incompatibleResponse }
    return data
  }

  private func requestPost(_ method: String, id: Int64, suffix: String = "") async throws -> ShaftPlazaPost {
    guard id > 0 else { throw Failure.invalidRequest }
    let data = try await session.request(method, path: Self.posts + "/\(id)" + suffix)
    let post = try ShaftServiceSession.decode(ShaftPlazaPost.self, from: data)
    guard post.valid, post.id == id else { throw Failure.incompatibleResponse }
    return post
  }

  private struct Page: Decodable {
    let items: [ShaftPlazaPost]
    let nextBefore: Int64?
  }
}
