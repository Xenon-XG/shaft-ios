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
  private let reactions: [ShaftPlazaReaction]?
  private let commentsPreview: [ShaftPlazaReplyPreview]?
  private let objectExtensions: ShaftPlazaLinkedArtwork?

  public var replyPreviews: [ShaftPlazaReplyPreview] {
    var seen: Set<Int64> = []
    return (commentsPreview ?? []).filter {
      $0.id > 0 && $0.uid > 0 && !$0.text.isEmpty && seen.insert($0.id).inserted
    }
  }

  public var linkedArtwork: Artwork? {
    guard images.isEmpty, let artwork = objectExtensions?.illust?.artwork,
      linkedWork == .artwork(artwork.id), artwork.kind?.rawValue == objectType
    else { return nil }
    return artwork
  }

  public var postReactions: [ShaftPlazaReaction] {
    var seen: Set<ShaftPlazaReaction.Key> = []
    return (reactions ?? []).filter { $0.id.isValid && $0.count >= 0 && seen.insert($0.id).inserted }
  }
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

public struct ShaftPlazaReaction: Decodable, Identifiable, Sendable {
  public enum Key: Hashable, Sendable {
    case emoji(String)
    case sticker(Int64)

    fileprivate var isValid: Bool {
      switch self {
      case .emoji(let value):
        !value.isEmpty && value.utf8.count <= 64 && value != "." && value != ".."
          && value.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\%?#").union(.controlCharacters)) == nil
      case .sticker(let id): id > 0
      }
    }

    fileprivate var path: String? {
      guard isValid else { return nil }
      switch self {
      case .emoji(let value):
        return value.addingPercentEncoding(
          withAllowedCharacters: CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"))
      case .sticker(let id): return "stickers/\(id)"
      }
    }
  }

  public let emoji: String
  public let count: Int
  public let selected: Bool
  public let stickerId: Int64?
  public var id: Key { stickerId.map(Key.sticker) ?? .emoji(emoji) }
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

  let session: ShaftServiceSession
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

  public func setReaction(
    _ selected: Bool, post id: Int64, reaction: ShaftPlazaReaction.Key
  ) async throws -> ShaftPlazaPost {
    guard let path = reaction.path else { throw Failure.invalidRequest }
    let post = try await requestPost(selected ? "PUT" : "DELETE", id: id, suffix: "/reactions/" + path)
    guard post.postReactions.contains(where: { $0.id == reaction && $0.selected }) == selected
    else { throw Failure.incompatibleResponse }
    return post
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
      (1...ShaftPlazaUpload.maxBytes).contains(data.count)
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

public enum ShaftPlazaReportTarget: String, CaseIterable, Identifiable, Sendable {
  case post, user
  public var id: Self { self }
}

public enum ShaftPlazaReportReason: String, CaseIterable, Identifiable, Sendable {
  case childSafety = "child_safety"
  case sexual, violence, hate, harassment, privacy, advertising, spam, illegal, other
  public var id: Self { self }
}

public struct ShaftPlazaReportReceipt: Decodable, Sendable {
  public let id: Int64
  public let status: String
  public let duplicate: Bool
}

public struct ShaftPlazaBlockedUser: Decodable, Identifiable, Sendable {
  public let uid: Int64
  public let displayName: String
  public var id: Int64 { uid }
}

extension ShaftPlaza {
  public func report(
    post id: Int64, target: ShaftPlazaReportTarget, reason: ShaftPlazaReportReason, details: String,
    attachments: [ShaftPlazaMedia] = []
  ) async throws -> ShaftPlazaReportReceipt {
    guard id > 0 else { throw Failure.invalidRequest }
    let body = try JSONEncoder().encode(Report(
      targetType: target.rawValue, reason: reason.rawValue,
      details: details.trimmingCharacters(in: .whitespacesAndNewlines),
      mediaIds: mediaIDs(attachments, limit: 3)))
    let data = try await session.request("POST", path: Self.posts + "/\(id)/reports", body: body)
    let receipt = try ShaftServiceSession.decode(ShaftPlazaReportReceipt.self, from: data)
    guard receipt.id > 0, !receipt.status.isEmpty else { throw Failure.incompatibleResponse }
    return receipt
  }

  public func blockedUsers() async throws -> [ShaftPlazaBlockedUser] {
    let data = try await session.request("GET", path: "/v1/plaza/blocks")
    let result = try ShaftServiceSession.decode(BlockedList.self, from: data)
    var seen: Set<Int64> = []
    return result.items.filter { $0.uid > 0 && $0.uid != session.accountID && seen.insert($0.uid).inserted }
  }

  public func setBlocked(_ blocked: Bool, user id: Int64) async throws {
    guard id > 0, id != session.accountID else { throw Failure.invalidRequest }
    let data = try await session.request(blocked ? "PUT" : "DELETE", path: "/v1/plaza/blocks/\(id)")
    let result = try ShaftServiceSession.decode(Acknowledgement.self, from: data)
    guard result.ok else { throw Failure.incompatibleResponse }
  }

  private struct Report: Encodable {
    let targetType: String
    let reason: String
    let details: String
    let mediaIds: [String]
  }

  private struct BlockedList: Decodable {
    let items: [ShaftPlazaBlockedUser]
  }

}

public enum ShaftPlazaReferenceKind: String, CaseIterable, Identifiable, Sendable {
  case illustration = "illust"
  case manga, novel
  case artist = "user"

  public var id: Self { self }
}

public struct ShaftPlazaDraft: Sendable {
  public struct Reference: Sendable {
    public let kind: ShaftPlazaReferenceKind
    public let id: Int64

    public init(kind: ShaftPlazaReferenceKind, id: Int64) {
      self.kind = kind
      self.id = id
    }
  }

  public let requestID: UUID
  public let title: String
  public let text: String
  public let replyTo: Int64?
  public let reference: Reference?

  public init(requestID: UUID, title: String, text: String, replyTo: Int64?, reference: Reference?) {
    self.requestID = requestID
    self.title = title
    self.text = text
    self.replyTo = replyTo
    self.reference = reference
  }

  public var isValid: Bool { isValid(hasAttachments: false) }

  public func isValid(hasAttachments: Bool) -> Bool {
    let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
    let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return self.title.unicodeScalars.count <= 120 && self.text.unicodeScalars.count <= 2_000
      && (!title.isEmpty || !text.isEmpty || reference != nil || hasAttachments)
      && (replyTo.map { $0 > 0 } ?? true)
      && (reference.map { $0.id > 0 } ?? true)
  }
}

extension ShaftPlaza {
  public static let policyVersion = "2026-09-16"

  public func publish(
    _ draft: ShaftPlazaDraft, displayName: String, acceptedPolicy version: String,
    attachments: [ShaftPlazaMedia] = [], linkedArtwork: Artwork? = nil
  ) async throws -> ShaftPlazaPost {
    guard draft.isValid(hasAttachments: !attachments.isEmpty), version == Self.policyVersion
    else { throw Failure.invalidRequest }
    let request = Publish(
      requestId: draft.requestID.uuidString, text: draft.text.trimmingCharacters(in: .whitespacesAndNewlines),
      displayName: displayName, mediaIds: try mediaIDs(attachments, limit: 9),
      objectId: draft.reference?.id, objectType: draft.reference?.kind.rawValue,
      replyTo: draft.replyTo, title: draft.title.trimmingCharacters(in: .whitespacesAndNewlines),
      policyVersion: version, objectExtensions: ShaftPlazaLinkedArtwork(linkedArtwork, for: draft.reference))
    let data = try await session.request("POST", path: Self.posts, body: JSONEncoder().encode(request))
    let result = try ShaftServiceSession.decode(ShaftPlazaPost.self, from: data)
    guard result.valid, result.uid == session.accountID, result.replyTo == draft.replyTo
    else { throw Failure.incompatibleResponse }
    return result
  }

  public func delete(_ post: ShaftPlazaPost) async throws {
    guard post.id > 0, post.uid == session.accountID else { throw Failure.invalidRequest }
    let data = try await session.request("DELETE", path: Self.posts + "/\(post.id)")
    let acknowledgement = try ShaftServiceSession.decode(Acknowledgement.self, from: data)
    guard acknowledgement.ok else { throw Failure.incompatibleResponse }
  }

  private struct Publish: Encodable {
    let requestId: String
    let text: String
    let displayName: String
    let mediaIds: [String]
    let objectId: Int64?
    let objectType: String?
    let replyTo: Int64?
    let title: String
    let policyVersion: String
    let objectExtensions: ShaftPlazaLinkedArtwork?
  }

  private struct Acknowledgement: Decodable {
    let ok: Bool
  }
}
