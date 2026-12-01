import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func cloudHistoryUsesAccountScopedPagingAndEncodesOpaqueCursors() async throws {
  let transport = PixivClient { request in
    let url = try #require(request.url)
    #expect(url.host == "history.example.test")
    #expect(url.path == "/compat/v1/history/12")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer sample_token")
    #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
    let query = components.queryItems ?? []
    #expect(query.contains(URLQueryItem(name: "type", value: "illust,manga")))
    #expect(query.contains(URLQueryItem(name: "q", value: "星 + 夜")))
    let text: String
    if query.contains(where: { $0.name == "before" }) {
      #expect(query.contains(URLQueryItem(name: "before", value: "t+=a/b")))
      #expect(components.percentEncodedQuery?.contains("t%2B") == true)
      text = #"{"uid":12,"items":[],"nextCursor":"t+=a/b"}"#
    } else {
      text = #"""
        {"uid":12,"items":[
          {"target_type":"manga","target_id":32,"viewed_at":1234000,"thumb_url":"https://wrong.test/a.jpg",
           "payload":{"title":"Archive","image_urls":{"medium":"https://i.pximg.net/m.jpg"}}},
          {"target_type":"novel","target_id":50,"viewed_at":1234001,"title":"Wrong category"}],
         "nextCursor":"t+=a/b"}
        """#
    }
    return try cloudHistoryReply(text, at: url)
  }
  let cloud = try #require(ShaftCloudHistory(
    endpoint: "https://history.example.test:443/compat/", accountID: 12, token: "sample_token", transport: transport))
  #expect(cloud.endpoint.absoluteString == "https://history.example.test/compat")
  let query = ShaftHistoryQuery(kind: .artwork, search: "星 + 夜")
  let page = try await cloud.page(query)
  let entry = try #require(page.items.first)
  #expect(page.items.count == 1)
  #expect(entry.title == "Archive")
  #expect(entry.artworkKind == .manga)
  #expect(entry.thumbnail?.host == "i.pximg.net")
  #expect(entry.date == Date(timeIntervalSince1970: 1234))
  let cursor = try #require(page.next)
  let last = try await cloud.page(query, cursor: cursor)
  #expect(last.next == nil)
  await #expect(throws: ShaftCloudHistory.Failure.invalidRequest) {
    try await cloud.page(.init(kind: .novel), cursor: cursor)
  }
  await #expect(throws: ShaftCloudHistory.Failure.invalidRequest) {
    try await cloud.page(query, cursor: .history(19, query, "t+=a/b"))
  }
}

@Test func cloudHistoryReportsOriginalTimestampsAndDeletesOnlyTheRequestedScope() async throws {
  let transport = PixivClient { request in
    let url = try #require(request.url)
    switch (request.httpMethod, url.path) {
    case ("POST", "/v1/history/12"):
      let data = try #require(request.httpBody)
      let json = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
      let rows = try #require(json["items"] as? [[String: Any]])
      #expect(rows.count == 1)
      #expect(rows.first?["target_type"] as? String == "manga")
      #expect(rows.first?["viewed_at"] as? Int64 == 1_234_567)
      let preview = try #require(rows.first?["payload"] as? [String: Any])
      #expect(preview["id"] as? Int64 == 32)
      #expect(preview["type"] as? String == "manga")
      #expect(preview["title"] as? String == "Archive")
      #expect(preview["image_urls"] == nil)
      return try cloudHistoryReply(#"{"upserted":1,"total":1}"#, at: url)
    case ("DELETE", "/v1/history/12/manga/32"), ("DELETE", "/v1/history/12"):
      return try cloudHistoryReply(#"{"ok":true}"#, at: url)
    default:
      throw URLError(.unsupportedURL)
    }
  }
  let cloud = try #require(ShaftCloudHistory(
    endpoint: "https://history.example.test", accountID: 12, token: "sample_token", transport: transport))
  let entry = HistoryEntry(kind: .artwork, targetID: 32, title: "Archive",
    thumbnail: URL(string: "https://wrong.test/invalid.jpg"),
    date: Date(timeIntervalSince1970: 1234.567), artworkKind: .manga)
  try await cloud.report([entry])
  try await cloud.delete(entry)
  try await cloud.clear()
}

@Test func cloudHistoryRejectsInvalidCredentialsMismatchedAccountsAndRedirectedResponses() async throws {
  #expect(ShaftCloudHistory(endpoint: "http://history.example.test", accountID: 12, token: "valid") == nil)
  #expect(ShaftCloudHistory(endpoint: "https://history.example.test", accountID: 12, token: "a\r\nb") == nil)
  let query = ShaftHistoryQuery(kind: .artist)
  let mismatchedTransport = PixivClient { request in
    let url = try #require(request.url)
    return try cloudHistoryReply(#"{"uid":19,"items":[]}"#, at: url)
  }
  let mismatched = try #require(ShaftCloudHistory(
    endpoint: "https://history.example.test", accountID: 12, token: "valid",
    transport: mismatchedTransport))
  await #expect(throws: ShaftCloudHistory.Failure.incompatibleResponse) { try await mismatched.page(query) }
  let redirectedTransport = PixivClient { _ in
    let url = try #require(URL(string: "https://other.test/v1/history/12"))
    return try cloudHistoryReply(#"{"uid":12,"items":[]}"#, at: url)
  }
  let redirected = try #require(ShaftCloudHistory(
    endpoint: "https://history.example.test", accountID: 12, token: "valid",
    transport: redirectedTransport))
  await #expect(throws: ShaftCloudHistory.Failure.incompatibleResponse) { try await redirected.page(query) }
}

@Test func cloudHistoryUploadAcknowledgementKeepsNewerVisitsAcrossRelaunch() async throws {
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appending(path: "Pending.json")
  let history = BrowsingHistory(file: file)
  let first = HistoryEntry(kind: .artist, targetID: 23, title: "Artist", thumbnail: nil,
    date: Date(timeIntervalSince1970: 400))
  let latest = HistoryEntry(kind: .artist, targetID: 23, title: "Artist", thumbnail: nil,
    date: Date(timeIntervalSince1970: 500))
  _ = try await history.record(first)
  let uploaded = try await history.entries()
  _ = try await history.record(latest)
  try await history.acknowledge(uploaded)
  #expect(try await BrowsingHistory(file: file).entries() == [latest])
  try await history.acknowledge([latest])
  #expect(try await BrowsingHistory(file: file).entries().isEmpty)
}

private func cloudHistoryReply(_ text: String, at url: URL) throws -> (Data, HTTPURLResponse) {
  let response = try #require(
    HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
  return (Data(text.utf8), response)
}
