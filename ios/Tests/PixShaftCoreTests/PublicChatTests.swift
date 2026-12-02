import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PixShaftCore

@Test func publicChatLoadsOnlyThePublicRoomAndPaginatesBeforeTheOldestID() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    #expect(url.path == "/community/api/v1/chat/history")
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(query.contains(URLQueryItem(name: "room", value: "global")))
    #expect(query.contains(URLQueryItem(name: "before", value: "30")))
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    let json = """
      {"room":"global","limit":50,"items":[
        {"id":25,"uid":7,"ts":1750000000000,"display_name":"画友","illust_id":19,"text":"新作品",
         "reply_to":{"uid":6,"display_name":"作者","text":"已发布"}},
        {"id":23,"uid":4,"ts":1750000000000,"has_attachment":true},
        {"id":25,"uid":7,"ts":1750000000000},{"id":30,"uid":5,"ts":1750000000000}
      ]}
      """
    let http = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(json.utf8), http)
  }
  let chat = try #require(ShaftPublicChat(endpoint: " https://example.org/community/ ", client: client))
  let messages = try await chat.messages(before: 30)
  #expect(messages.map(\.id) == [23, 25])
  #expect(messages.first?.hasAttachment == true)
  #expect(messages.last?.reply?.name == "作者")
  #expect(messages.last?.artworkID == 19)
  #expect(messages.last?.date.timeIntervalSince1970 == 1750000000)
  #expect(ShaftPublicChat(endpoint: "http://example.org") == nil)
}

@Test func publicChatRejectsResponsesForAnyOtherRoom() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(#"{"room":"other","items":[]}"#.utf8), response)
  }
  let chat = try #require(ShaftPublicChat(endpoint: "https://example.org", client: client))
  await #expect(throws: PixivError.unexpectedResponse) { try await chat.messages() }
}
