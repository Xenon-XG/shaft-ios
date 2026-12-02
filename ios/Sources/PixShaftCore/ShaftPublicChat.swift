import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct PublicChatMessage: Decodable, Identifiable, Sendable {
  public let id: Int64
  public let uid: Int64
  public let displayName: String?
  public let text: String?
  public let artworkID: Int64?
  public let stickerID: Int64?
  public let hasAttachment: Bool?
  public let reply: Reply?
  private let timestamp: Int64

  public var date: Date { Date(timeIntervalSince1970: Double(timestamp) / 1000) }
  public var author: String { displayName.flatMap { $0.isEmpty ? nil : $0 } ?? "用户 \(uid)" }

  public struct Reply: Decodable, Sendable {
    public let uid: Int64
    public let name: String?
    public let text: String?

    private enum CodingKeys: String, CodingKey { case uid, text, name = "display_name" }
  }

  private enum CodingKeys: String, CodingKey {
    case id, uid, text, displayName = "display_name", artworkID = "illust_id", timestamp = "ts"
    case stickerID = "sticker_id", hasAttachment = "has_attachment", reply = "reply_to"
  }
}

public struct ShaftPublicChat: Sendable {
  public let endpoint: URL
  private let client: PixivClient

  public init?(endpoint: String, client: PixivClient = PixivClient()) {
    guard let url = ShaftServiceSession.httpsEndpoint(endpoint) else { return nil }
    self.endpoint = url
    self.client = client
  }

  public func messages(before cursor: Int64? = nil) async throws -> [PublicChatMessage] {
    let path = endpoint.appending(path: "api/v1/chat/history")
    guard var url = URLComponents(url: path, resolvingAgainstBaseURL: false) else { throw PixivError.invalidURL }
    var query = [URLQueryItem(name: "room", value: "global"), URLQueryItem(name: "limit", value: "50")]
    if let cursor {
      guard cursor > 0 else { throw PixivError.invalidURL }
      query.append(URLQueryItem(name: "before", value: String(cursor)))
    }
    url.queryItems = query
    guard let address = url.url else { throw PixivError.invalidURL }
    var request = URLRequest(url: address)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let data = try await client.fetch(request)
    struct Envelope: Decodable { let room: String; let items: [PublicChatMessage] }
    let page = try JSONDecoder().decode(Envelope.self, from: data)
    guard page.room == "global" else { throw PixivError.unexpectedResponse }
    var seen = Set<Int64>()
    return page.items.filter { item in
      item.id > 0 && item.uid > 0 && (cursor.map { item.id < $0 } ?? true) && seen.insert(item.id).inserted
    }.sorted { $0.id < $1.id }
  }
}
