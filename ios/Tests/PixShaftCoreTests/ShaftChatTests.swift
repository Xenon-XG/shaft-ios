import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PixShaftCore

private let inbox = """
  {"uid":1,"items":[
    {"kind":"global","room_id":"global"},
    {"kind":"dm","room_id":"144115188075855873","peer_uid":2,"peer_display_name":"朋友","unread_count":3,
     "last_message":{"id":52,"uid":2,"text":"新消息","ts":1750000000000}},
    {"kind":"dm","room_id":"144115188075855873","peer_uid":2},
    {"kind":"dm","room_id":"144115188075855873","peer_uid":3},
    {"kind":"dm","room_id":"other","peer_uid":999},
    {"kind":"dm","room_id":"1"},
    {"kind":"dm","room_id":"global","peer_uid":1}
  ],"next_cursor":"a+b=="}
  """

private func chatSession(_ respond: @escaping @Sendable (URLRequest) throws -> String) throws -> ShaftChatSession {
  let client = PixivClient { request in
    let url = try #require(request.url)
    let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(try respond(request).utf8), response)
  }
  let chat = try #require(ShaftPublicChat(endpoint: "https://example.org/community/", client: client))
  let session = ShaftChatSession(chat: chat, accountID: 1, sign: { "signed-\($0)" })
  return try #require(session)
}

@Test func shaftChatScopesConversationsAndSignsTheCanonicalTimestamp() async throws {
  let session = try chatSession { request in
    let url = try #require(request.url)
    let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    let ts = try #require(query.first { $0.name == "ts" }?.value)
    #expect(ts.count == 13)
    #expect(query.contains(URLQueryItem(name: "uid", value: "1")))
    #expect(query.contains(URLQueryItem(name: "cursor", value: "a+b==")))
    #expect(url.absoluteString.contains("a%2Bb"))
    #expect(request.value(forHTTPHeaderField: "X-Shaft-Sign") == "signed-1|\(ts)")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(url.path == "/community/api/v1/chat/conversations")
    return inbox
  }
  let page = try await session.conversations(cursor: "a+b==")
  #expect(page.nextCursor == nil)
  #expect(page.conversations.count == 1)
  let room = try #require(page.conversations.first)
  #expect(room.peerID == 2)
  #expect(room.name == "朋友")
  #expect(room.unread == 3)
  #expect(room.preview == "新消息")
  let other = try chatSession { _ in
    Issue.record("A different login must not reuse a prior session's room")
    return inbox
  }
  await #expect(throws: ShaftChatError.invalidRoom) { try await other.messages(in: room) }
  await #expect(throws: ShaftChatError.invalidRoom) { try await other.markRead(room, through: 52) }
  #expect(throws: ShaftChatError.invalidRoom) { try other.socket(for: room) }
  let url = try session.socketURL()
  #expect(url.scheme == "wss")
  #expect(url.path == "/community/api/v1/chat/ws")
  let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
  let ts = try #require(query.first { $0.name == "ts" }?.value)
  #expect(query.contains(URLQueryItem(name: "sig", value: "signed-1|\(ts)")))
}

@Test func shaftChatValidatesHistoryAndReadReceipts() async throws {
  let session = try chatSession { request in
    let url = try #require(request.url)
    switch url.lastPathComponent {
    case "conversations": return inbox
    case "history":
      let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
      #expect(query.contains(URLQueryItem(name: "room", value: "144115188075855873")))
      #expect(query.contains(URLQueryItem(name: "before", value: "60")))
      return """
        {"room":"144115188075855873","items":[
          {"uid":1,"id":50,"client_msg_id":"original-1","ts":1750000000000,"text":"第一条"},
          {"uid":1,"id":51,"client_msg_id":"original-1","ts":1750000000000,"text":"重复消息"},
          {"uid":2,"id":52,"client_msg_id":"original-1","ts":1750000000001,"sticker_id":"42"}
        ]}
        """
    case "read":
      #expect(request.httpMethod == "POST")
      #expect(url.path == "/community/api/v1/chat/conversations/144115188075855873/read")
      let data = try #require(request.httpBody)
      let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
      let ts = try #require(body["ts"] as? String)
      #expect(request.value(forHTTPHeaderField: "X-Shaft-Sign") == "signed-1|\(ts)")
      #expect(body["last_read_message_id"] as? Int == 52)
      #expect(body["uid"] as? Int == 1)
      return #"{"room":"144115188075855873","ok":true,"last_read_message_id":52}"#
    default: throw ShaftChatError.invalidResponse
    }
  }
  let page = try await session.conversations()
  let room = try #require(page.conversations.first)
  let messages = try await session.messages(in: room, before: 60)
  #expect(messages.map(\.id) == [50, 52])
  #expect(messages.last?.stickerID == 42)
  try await session.markRead(room, through: 52)
  await #expect(throws: ShaftChatError.invalidRoom) { try await session.markRead(room, through: 0) }
}

@Test func shaftChatRefusesCrossAccountHistoryAndBroadcasts() async throws {
  let session = try chatSession { request in
    if request.url?.lastPathComponent == "conversations" { return inbox }
    return #"{"room":"144115188075855873","items":[{"uid":99,"id":52,"ts":1750000000000}]}"#
  }
  let page = try await session.conversations()
  let room = try #require(page.conversations.first)
  await #expect(throws: ShaftChatError.invalidRoom) { try await session.messages(in: room) }
  let wrongOwner = try chatSession { _ in #"{"uid":2,"items":[]}"# }
  await #expect(throws: ShaftChatError.invalidRoom) { try await wrongOwner.conversations() }
  let broadcast = Data(#"{"kind":"msg","room":"global","uid":2,"ts":1750000000000,"client_msg_id":"original-1"}"#.utf8)
  let frame = try JSONDecoder().decode(ShaftChatFrame.self, from: broadcast)
  #expect(frame.event(data: broadcast, accountID: 1, conversation: room) == nil)
  guard case .message(let original) = frame.event(data: broadcast, accountID: 1, conversation: nil) else {
    Issue.record("A valid broadcast must be delivered")
    return
  }
  #expect(original.messageKey == "2:original-1")
  #expect(original.id == 0)
  let reply = ShaftChatDraft(text: "  你好  ", replyingTo: original, stickerID: 30)
  let encoded = try reply.frame(room: nil)
  let body = try #require(JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any])
  #expect(body["room"] as? String == "global")
  #expect(body["to_uid"] == nil)
  #expect(body["text"] as? String == "你好")
  #expect(body["sticker_id"] as? String == "30")
  #expect(body["client_msg_id"] as? String == reply.id)
  let quoted = try #require(body["reply_to"] as? [String: Any])
  #expect(quoted["uid"] as? Int == 2)
  #expect(quoted["client_msg_id"] as? String == "original-1")
  let dm = try ShaftChatDraft(text: "私信").frame(room: room)
  let dmBody = try #require(JSONSerialization.jsonObject(with: Data(dm.utf8)) as? [String: Any])
  #expect(dmBody["room"] == nil)
  #expect(dmBody["to_uid"] as? Int == 2)
  #expect(throws: ShaftChatError.invalidMessage) { try ShaftChatDraft(text: " ").frame(room: nil) }
  #expect(throws: ShaftChatError.invalidMessage) {
    try ShaftChatDraft(text: String(repeating: "😃", count: 1025)).frame(room: nil)
  }
  #expect(throws: ShaftChatError.frameTooLarge) {
    try ShaftChatDraft(text: String(repeating: "\\", count: 2048)).frame(room: nil)
  }
}

#if canImport(CryptoKit)
@Test func shaftChatSignsWithTheRawKeyBytes() async throws {
  let chat = try #require(ShaftPublicChat(endpoint: "https://example.org"))
  let session = try #require(ShaftChatSession(chat: chat, accountID: 1, signingKey: "fixture-only"))
  let url = try session.socketURL()
  let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
  let signature = try #require(items.first { $0.name == "sig" }?.value)
  #expect(signature.count == 64)
  #expect(signature.allSatisfy { "0123456789abcdef".contains($0) })
  #expect(ShaftChatSession(chat: chat, accountID: 1, signingKey: "") == nil)
}
#endif
