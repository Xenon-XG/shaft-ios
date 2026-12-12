import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct ShaftChatDraft: Sendable {
  public let id = UUID().uuidString
  public let text: String
  public let reply: PublicChatMessage?
  public let stickerID: Int64?

  public init(text: String, replyingTo reply: PublicChatMessage? = nil, stickerID: Int64? = nil) {
    self.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
    self.reply = reply
    self.stickerID = stickerID
  }

  func frame(room: ShaftChatConversation?) throws -> String {
    struct Reply: Encodable {
      let uid: Int64
      let client_msg_id: String
    }
    struct Frame: Encodable {
      let kind = "msg"
      let client_msg_id: String
      let room: String?
      let to_uid: Int64?
      let text: String
      let reply_to: Reply?
      let sticker_id: String?
    }

    guard (!text.isEmpty || stickerID != nil), text.utf16.count <= 2048,
      stickerID.map({ $0 > 0 }) ?? true else { throw ShaftChatError.invalidMessage }
    var quote: Reply?
    if let reply {
      guard reply.canReply, let clientID = reply.clientID else { throw ShaftChatError.invalidMessage }
      quote = Reply(uid: reply.uid, client_msg_id: clientID)
    }
    let frame = Frame(client_msg_id: id, room: room == nil ? "global" : nil, to_uid: room?.peerID,
                      text: text.isEmpty ? "[贴纸]" : text, reply_to: quote, sticker_id: stickerID.map { String($0) })
    let value = String(decoding: try JSONEncoder().encode(frame), as: UTF8.self)
    guard value.utf16.count <= 4096 else { throw ShaftChatError.frameTooLarge }
    return value
  }
}

public enum ShaftChatEvent: Sendable {
  case message(PublicChatMessage)
  case publicSending(Bool)
  case failure(clientID: String?, reason: String)
}

struct ShaftChatFrame: Decodable {
  let kind: String
  let uid: Int64?
  let room: String?
  let client_msg_id: String?
  let code: String?
  let message: String?
  let global_send_enabled: Bool?
  let enabled: Bool?

  func event(data: Data, accountID: Int64, conversation: ShaftChatConversation?) -> ShaftChatEvent? {
    switch kind {
    case "msg":
      guard room == (conversation?.id ?? "global"), let uid, uid > 0,
        conversation == nil || uid == accountID || uid == conversation?.peerID,
        let row = try? JSONDecoder().decode(PublicChatMessage.self, from: data),
        row.id > 0 || row.canReply else { return nil }
      return .message(row)
    case "global_send_state":
      guard conversation == nil, let enabled else { return nil }
      return .publicSending(enabled)
    case "err":
      let fallback = switch code {
      case "global_send_disabled": "公共聊天室当前已关闭发言。"
      case "rate_limited": "发送过快，请稍后重试。"
      case "reply_target_not_found", "bad_reply_to": "原消息已不可用，请取消引用后重试。"
      case "frame_too_large", "bad_text_length": "请缩短消息后重试。"
      default: "发送失败，请稍后重试。"
      }
      return .failure(clientID: client_msg_id, reason: message.flatMap { $0.isEmpty ? nil : $0 } ?? fallback)
    default: return nil
    }
  }
}

public final class ShaftChatSocket: Sendable {
  private let accountID: Int64
  private let room: ShaftChatConversation?
  private let session: URLSession
  private let socket: URLSessionWebSocketTask

  init(request: URLRequest, accountID: Int64, room: ShaftChatConversation?) {
    self.accountID = accountID
    self.room = room
    let config = URLSessionConfiguration.ephemeral
    config.httpCookieStorage = nil
    config.httpShouldSetCookies = false
    config.timeoutIntervalForRequest = 20
    let session = URLSession(configuration: config, delegate: RejectRedirects(), delegateQueue: nil)
    self.session = session
    socket = session.webSocketTask(with: request)
    socket.maximumMessageSize = 256 * 1024
  }

  var unauthorized: Bool { (socket.response as? HTTPURLResponse)?.statusCode == 401 }

  /// Wait for an authenticated hello before exposing the composer.
  func connect() async throws -> Bool {
    socket.resume()
    let data = try await receive()
    guard let frame = try? JSONDecoder().decode(ShaftChatFrame.self, from: data),
      frame.kind == "hello", frame.uid == accountID else { throw ShaftChatError.configuration }
    return room != nil || frame.global_send_enabled != false
  }

  public func next() async throws -> ShaftChatEvent {
    while true {
      try Task.checkCancellation()
      let data = try await receive()
      guard let frame = try? JSONDecoder().decode(ShaftChatFrame.self, from: data),
        let event = frame.event(data: data, accountID: accountID, conversation: room) else { continue }
      return event
    }
  }

  public func send(_ draft: ShaftChatDraft) async throws {
    let frame = try draft.frame(room: room)
    do { try await socket.send(.string(frame)) }
    catch { throw ShaftChatError.disconnected }
  }

  private func receive() async throws -> Data {
    do {
      let frame = try await socket.receive()
      switch frame {
      case .data(let data): return data
      case .string(let value): return Data(value.utf8)
      @unknown default: throw ShaftChatError.invalidResponse
      }
    } catch {
      if socket.closeCode == .policyViolation, socket.closeReason == Data("replaced".utf8) {
        throw ShaftChatError.replaced
      }
      if (socket.response as? HTTPURLResponse)?.statusCode == 401 { throw ShaftChatError.configuration }
      throw ShaftChatError.disconnected
    }
  }

  public func close() {
    socket.cancel(with: .goingAway, reason: nil)
    session.invalidateAndCancel()
  }
}
