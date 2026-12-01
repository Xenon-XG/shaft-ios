import Foundation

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
  public typealias Failure = ShaftServiceSession.Failure

  private let session: ShaftServiceSession
  public var endpoint: URL { session.endpoint }
  public var accountID: Int64 { session.accountID }
  public var canRenew: Bool { session.canRenew }

  public init?(endpoint: String, accountID: Int64, token: String, transport: PixivClient = PixivClient()) {
    guard let credential = ShaftServiceCredential(accessToken: token),
      let session = ShaftServiceSession(
        endpoint: endpoint, accountID: accountID, credential: credential, transport: transport)
    else { return nil }
    self.init(session: session)
  }

  public init(session: ShaftServiceSession) { self.session = session }

  public func close() async { await session.close() }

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
    let data = try await session.request("GET", path: basePath, parameters: parameters)
    let result = try ShaftServiceSession.decode(WirePage.self, from: data)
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
    let data = try await session.request("POST", path: basePath, body: JSONEncoder().encode(WireReport(items: items)))
    let acknowledgement = try ShaftServiceSession.decode(WireReport.Ack.self, from: data)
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
    let data = try await session.request("DELETE", path: basePath + path)
    let acknowledgement = try ShaftServiceSession.decode(DeleteAck.self, from: data)
    guard acknowledgement.ok else { throw Failure.incompatibleResponse }
  }

  private var basePath: String { "/v1/history/\(accountID)" }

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
