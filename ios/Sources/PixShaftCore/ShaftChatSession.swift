import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(CryptoKit)
import CryptoKit
#endif

public struct ShaftChatConversation: Identifiable, Sendable {
  public let id: String
  public let peerID: Int64
  public let name: String
  public let unread: Int
  public let preview: String?
  public let date: Date?
  public let lastMessageID: Int64?
  fileprivate let scope: UUID
}

public struct ShaftChatPage: Sendable {
  public let conversations: [ShaftChatConversation]
  public let nextCursor: String?
}

public enum ShaftChatError: LocalizedError, Equatable {
  case configuration, sourceSession, invalidRoom, invalidMessage, frameTooLarge, disconnected, replaced, invalidResponse
  case http(Int)

  public var errorDescription: String? {
    switch self {
    case .configuration: "聊天服务验证失败。请检查签名密钥和设备时间。"
    case .sourceSession: "此连接需要服务方为当前账号签发的 Shaft 源码授权会话和对应的 HTTPS 根地址。"
    case .invalidRoom: "此会话与当前账号不匹配，请返回聊天列表刷新。"
    case .invalidMessage: "请检查消息长度或重新选择要回复的消息。"
    case .frameTooLarge: "消息过长，请缩短后再发送。"
    case .disconnected: "聊天连接已断开。"
    case .replaced: "其他设备已连接此账号，需要继续聊天时可重新连接。"
    case .invalidResponse: "无法读取聊天服务返回的数据。"
    case .http(let code): "聊天服务请求失败（HTTP \(code)）。"
    }
  }
}

public struct ShaftChatSession: Sendable {
  public let chat: ShaftPublicChat
  public let accountID: Int64
  public let id = UUID()
  private enum Authorization: Sendable {
    case signature(@Sendable (String) -> String)
    case source(ShaftServiceSession)
  }
  private let authorization: Authorization

  public init?(
    chat: ShaftPublicChat, accountID: Int64, sourceCredential: ShaftServiceCredential,
    persist: (@Sendable (ShaftServiceCredential?) throws -> Void)? = nil
  ) {
    guard chat.endpoint.path.isEmpty, sourceCredential.isSourceSession,
      let service = ShaftServiceSession(endpoint: chat.endpoint.absoluteString, accountID: accountID,
                                       credential: sourceCredential, transport: chat.client, persist: persist)
    else { return nil }
    self.chat = chat
    self.accountID = accountID
    self.authorization = .source(service)
  }

  public func close() async {
    if case .source(let service) = authorization { await service.close() }
  }

  #if canImport(CryptoKit)
  public init?(chat: ShaftPublicChat, accountID: Int64, signingKey: String) {
    guard (1...4096).contains(signingKey.utf8.count),
      signingKey.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
    let key = Data(signingKey.utf8)
    self.init(chat: chat, accountID: accountID) { input in
      HMAC<SHA256>.authenticationCode(for: Data(input.utf8), using: SymmetricKey(data: key))
        .map { String(format: "%02x", $0) }.joined()
    }
  }
  #endif

  init?(chat: ShaftPublicChat, accountID: Int64, sign: @escaping @Sendable (String) -> String) {
    guard accountID > 0 else { return nil }
    self.chat = chat
    self.accountID = accountID
    self.authorization = .signature(sign)
  }

  private var timestamp: String { String(Int64(Date().timeIntervalSince1970 * 1000)) }

  public func conversations(cursor: String? = nil) async throws -> ShaftChatPage {
    struct Last: Decodable {
      let id: Int64
      let uid: Int64?
      let text: String?
      let ts: Int64
    }
    struct Row: Decodable {
      let kind: String
      let room_id: String
      let peer_uid: Int64?
      let peer_display_name: String?
      let unread_count: Int?
      let last_message: Last?
    }
    struct Page: Decodable {
      let uid: Int64
      let items: [Row]
      let next_cursor: String?
    }

    let ts = timestamp
    var query = [("uid", String(accountID)), ("ts", ts), ("limit", "50")]
    if let cursor { query.append(("cursor", cursor)) }
    let page: Page = try await request("GET", path: "/api/v1/chat/conversations", ts: ts, query: query)
    guard page.uid == accountID else { throw ShaftChatError.invalidRoom }
    var seen = Set<String>()
    var conversations: [ShaftChatConversation] = []
    for row in page.items where row.kind == "dm" {
      // Only open rooms returned by this signed inbox, with the current account as participant.
      guard let peer = row.peer_uid, peer > 0, peer != accountID,
        row.room_id == String(UInt64(min(peer, accountID)) ^ UInt64(max(peer, accountID)).byteSwapped),
        seen.insert(row.room_id).inserted else { continue }
      let last = row.last_message
      if let sender = last?.uid, sender != peer && sender != accountID { continue }
      let name = row.peer_display_name?.trimmingCharacters(in: .whitespacesAndNewlines)
      conversations.append(ShaftChatConversation(
        id: row.room_id, peerID: peer, name: name.flatMap { $0.isEmpty ? nil : $0 } ?? "用户 \(peer)",
        unread: max(0, row.unread_count ?? 0), preview: last?.text,
        date: last.map { Date(timeIntervalSince1970: Double($0.ts) / 1000) },
        lastMessageID: last?.id, scope: id))
    }
    let next = page.next_cursor.flatMap { $0.isEmpty || $0 == cursor ? nil : $0 }
    return ShaftChatPage(conversations: conversations, nextCursor: next)
  }

  public func messages(in room: ShaftChatConversation, before: Int64? = nil) async throws -> [PublicChatMessage] {
    guard room.scope == id else { throw ShaftChatError.invalidRoom }
    if case .source(let service) = authorization { try await service.checkOpen() }
    let messages = try await chat.history(room: room.id, before: before)
    if case .source(let service) = authorization { try await service.checkOpen() }
    guard messages.allSatisfy({ $0.uid == accountID || $0.uid == room.peerID }) else {
      throw ShaftChatError.invalidRoom
    }
    return messages
  }

  public func markRead(_ room: ShaftChatConversation, through messageID: Int64) async throws {
    struct Body: Encodable {
      let uid: Int64
      let ts: String
      let last_read_message_id: Int64
    }
    struct Response: Decodable {
      let ok: Bool
      let room: String
      let last_read_message_id: Int64
    }

    guard room.scope == id, messageID > 0 else { throw ShaftChatError.invalidRoom }
    let ts = timestamp
    let body = try JSONEncoder().encode(Body(uid: accountID, ts: ts, last_read_message_id: messageID))
    let result: Response = try await request("POST", path: "/api/v1/chat/conversations/\(room.id)/read",
                                             ts: ts, body: body)
    guard result.ok, result.room == room.id, result.last_read_message_id >= messageID else {
      throw ShaftChatError.invalidResponse
    }
  }

  private func request<Value: Decodable>(
    _ method: String, path: String, ts: String, query: [(String, String)] = [], body: Data? = nil
  ) async throws -> Value {
    let sign: @Sendable (String) -> String
    switch authorization {
    case .source(let service):
      let data = try await service.request(method, path: path, parameters: query, body: body)
      return try ShaftServiceSession.decode(Value.self, from: data)
    case .signature(let signer):
      sign = signer
    }
    guard var parts = URLComponents(url: chat.endpoint, resolvingAgainstBaseURL: false) else { throw PixivError.invalidURL }
    parts.percentEncodedPath += path
    if !query.isEmpty {
      parts.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
      parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }
    guard let url = parts.url else { throw PixivError.invalidURL }
    var request = URLRequest(url: url)
    request.httpMethod = method
    if let body {
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    request.setValue(sign("\(accountID)|\(ts)"), forHTTPHeaderField: "X-Shaft-Sign")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.cachePolicy = .reloadIgnoringLocalCacheData
    let (data, response) = try await chat.client.httpResponse(for: request)
    try Task.checkCancellation()
    switch response.statusCode {
    case 401, 403: throw ShaftChatError.configuration
    case 200..<300:
      guard let result = try? JSONDecoder().decode(Value.self, from: data) else { throw ShaftChatError.invalidResponse }
      return result
    default: throw ShaftChatError.http(response.statusCode)
    }
  }

  func socketRequest(for room: ShaftChatConversation?, retrying rejected: URLRequest? = nil) async throws -> URLRequest {
    if let room, room.scope != id { throw ShaftChatError.invalidRoom }
    if case .source(let service) = authorization { return try await service.chatSocketRequest(retrying: rejected) }
    return URLRequest(url: try socketURL())
  }

  public func connect(to room: ShaftChatConversation?) async throws -> (socket: ShaftChatSocket, canSend: Bool) {
    var request = try await socketRequest(for: room)
    for attempt in 0...1 {
      let socket = ShaftChatSocket(request: request, accountID: accountID, room: room)
      do {
        let canSend = try await withTaskCancellationHandler {
          try await socket.connect()
        } onCancel: { socket.close() }
        try Task.checkCancellation()
        return (socket, canSend)
      } catch {
        let retry = attempt == 0 && socket.unauthorized
        socket.close()
        try Task.checkCancellation()
        guard retry, case .source = authorization else { throw error }
        request = try await socketRequest(for: room, retrying: request)
      }
    }
    throw ShaftServiceSession.Failure.unauthorized
  }

  func socketURL() throws -> URL {
    let path = chat.endpoint.appending(path: "api/v1/chat/ws")
    guard var parts = URLComponents(url: path, resolvingAgainstBaseURL: false) else { throw PixivError.invalidURL }
    guard case .signature(let sign) = authorization else { throw ShaftChatError.configuration }
    let ts = timestamp
    parts.scheme = "wss"
    // v advertises the compatible Shaft protocol revision for global broadcasts.
    parts.queryItems = [URLQueryItem(name: "uid", value: String(accountID)), URLQueryItem(name: "ts", value: ts),
                        URLQueryItem(name: "sig", value: sign("\(accountID)|\(ts)")), URLQueryItem(name: "v", value: "43800")]
    guard let url = parts.url else { throw PixivError.invalidURL }
    return url
  }
}
