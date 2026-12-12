import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct PublicChatMessage: Decodable, Identifiable, Sendable {
  public let id: Int64
  public let uid: Int64
  public let clientID: String?
  public let displayName: String?
  public let text: String?
  public let artworkID: Int64?
  public let stickerID: Int64?
  public let hasAttachment: Bool?
  public let reply: Reply?
  private let timestamp: Int64

  public var date: Date { Date(timeIntervalSince1970: Double(timestamp) / 1000) }
  public var author: String { displayName.flatMap { $0.isEmpty ? nil : $0 } ?? "用户 \(uid)" }
  public var messageKey: String {
    if let clientID, !clientID.isEmpty { return "\(uid):\(clientID)" }
    return "server:\(id)"
  }
  public var canReply: Bool { clientID.map(Self.validClientID) ?? false }

  static func validClientID(_ value: String) -> Bool {
    (8...64).contains(value.utf8.count) && value.utf8.allSatisfy {
      (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 45 || $0 == 95
    }
  }

  public struct Reply: Decodable, Sendable {
    public let uid: Int64
    public let name: String?
    public let text: String?
    public let clientID: String?

    private enum CodingKeys: String, CodingKey { case uid, text, name = "display_name", clientID = "client_msg_id" }
  }

  private enum CodingKeys: String, CodingKey {
    case id, uid, text, displayName = "display_name", artworkID = "illust_id", timestamp = "ts"
    case stickerID = "sticker_id", hasAttachment = "has_attachment", reply = "reply_to"
    case clientID = "client_msg_id"
  }

  public init(from decoder: Decoder) throws {
    let row = try decoder.container(keyedBy: CodingKeys.self)
    // Broadcasts receive a server ID only after they are persisted in history.
    id = try row.decodeIfPresent(Int64.self, forKey: .id) ?? 0
    uid = try row.decode(Int64.self, forKey: .uid)
    clientID = try row.decodeIfPresent(String.self, forKey: .clientID)
    displayName = try row.decodeIfPresent(String.self, forKey: .displayName)
    text = try row.decodeIfPresent(String.self, forKey: .text)
    artworkID = try row.decodeIfPresent(Int64.self, forKey: .artworkID)
    if let number = try? row.decode(Int64.self, forKey: .stickerID) {
      stickerID = number
    } else {
      stickerID = (try? row.decode(String.self, forKey: .stickerID)).flatMap(Int64.init)
    }
    hasAttachment = try row.decodeIfPresent(Bool.self, forKey: .hasAttachment)
    reply = try row.decodeIfPresent(Reply.self, forKey: .reply)
    timestamp = try row.decode(Int64.self, forKey: .timestamp)
  }
}

public struct ShaftPublicChat: Sendable {
  public let endpoint: URL
  let client: PixivClient

  public init?(endpoint: String, client: PixivClient = PixivClient()) {
    guard let url = ShaftServiceSession.httpsEndpoint(endpoint) else { return nil }
    self.endpoint = url
    self.client = client
  }

  public func messages(before cursor: Int64? = nil) async throws -> [PublicChatMessage] {
    try await history(room: "global", before: cursor)
  }

  func history(room: String, before cursor: Int64?) async throws -> [PublicChatMessage] {
    let path = endpoint.appending(path: "api/v1/chat/history")
    guard var url = URLComponents(url: path, resolvingAgainstBaseURL: false) else { throw PixivError.invalidURL }
    var query = [URLQueryItem(name: "room", value: room), URLQueryItem(name: "limit", value: "50")]
    if let cursor {
      guard cursor > 0 else { throw PixivError.invalidURL }
      query.append(URLQueryItem(name: "before", value: String(cursor)))
    }
    url.queryItems = query
    guard let address = url.url else { throw PixivError.invalidURL }
    var request = URLRequest(url: address, cachePolicy: .reloadIgnoringLocalCacheData)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let data = try await client.fetch(request)
    struct Envelope: Decodable { let room: String; let items: [PublicChatMessage] }
    let page = try JSONDecoder().decode(Envelope.self, from: data)
    guard page.room == room else { throw PixivError.unexpectedResponse }
    var seen = Set<Int64>()
    var keys = Set<String>()
    return page.items.filter { item in
      item.id > 0 && item.uid > 0 && (cursor.map { item.id < $0 } ?? true)
        && seen.insert(item.id).inserted && keys.insert(item.messageKey).inserted
    }.sorted { $0.id < $1.id }
  }
}
