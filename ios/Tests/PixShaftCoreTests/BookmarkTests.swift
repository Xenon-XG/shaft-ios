import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func bulkBookmarkSkipsExistingTagsAndChecksTheStateBeforeWriting() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    let fields = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let data: String
    switch url.path {
    case "/v2/illust/bookmark/detail":
      #expect(fields.contains(URLQueryItem(name: "illust_id", value: "1")))
      data = #"{"bookmark_detail":{"restrict":"private","is_bookmarked":true,"tags":[{"name":"Keep","is_registered":true}]}}"#
    case "/v2/novel/bookmark/detail":
      if fields.contains(URLQueryItem(name: "novel_id", value: "2")) {
        data = #"{"bookmark_detail":{"is_bookmarked":false}}"#
      } else {
        data = #"{"bookmark_detail":{}}"#
      }
    case "/v2/novel/bookmark/add":
      let body = String(decoding: try #require(request.httpBody), as: UTF8.self)
      #expect(body.contains("novel_id=2"))
      #expect(body.contains("restrict=public"))
      data = "{}"
    default:
      Issue.record("Unexpected bookmark mutation")
      throw PixivError.unexpectedResponse
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(data.utf8), response)
  }
  let access = PixivAccess(token: "fixture", clientTime: "time", clientHash: "hash")
  let existing = PendingChange(
    kind: .artworkBookmark, targetID: 1, enabled: true,
    bookmarkVisibility: .publicOnly, onlyIfNeeded: true)
  try await client.applyBookmarkChange(existing, access: access)
  let new = PendingChange(
    kind: .novelBookmark, targetID: 2, enabled: true,
    bookmarkVisibility: .publicOnly, onlyIfNeeded: true)
  try await client.applyBookmarkChange(new, access: access)
  let unknown = PendingChange(kind: .novelBookmark, targetID: 3, enabled: true, onlyIfNeeded: true)
  await #expect(throws: PixivError.unexpectedResponse) {
    try await client.applyBookmarkChange(unknown, access: access)
  }
}

@Test func bookmarkTagsUseTheChosenKindAndVisibilityAndEncodeEachTag() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fake-token")
    let body: String
    switch url.path {
    case "/v2/novel/bookmark/detail":
      #expect(params.contains(URLQueryItem(name: "novel_id", value: "42")))
      body =
        #"{"bookmark_detail":{"restrict":"public","is_bookmarked":true,"tags":[{"name":"猫","is_registered":true}]}}"#
    case "/v1/user/bookmark-tags/illust":
      #expect(params.contains(URLQueryItem(name: "user_id", value: "50")))
      #expect(params.contains(URLQueryItem(name: "restrict", value: "private")))
      body = #"{"bookmark_tags":[{"name":"参考","count":4}]}"#
    case "/v1/user/bookmarks/novel":
      #expect(params.contains(URLQueryItem(name: "tag", value: "猫 + 犬")))
      body = #"{"novels":[]}"#
    case "/v2/novel/bookmark/add":
      let encoded = String(decoding: try #require(request.httpBody), as: UTF8.self)
      let form = URLComponents(string: "https://example.test/?" + encoded)?.queryItems ?? []
      #expect(form.contains(URLQueryItem(name: "restrict", value: "public")))
      #expect(form.filter { $0.name == "tags[]" }.compactMap(\.value) == ["猫", "犬 + 鳥"])
      body = "{}"
    default: throw URLError(.unsupportedURL)
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
  }
  let access = PixivAccess(token: "fake-token", clientTime: "time", clientHash: "hash")
  let details = try await client.bookmarkDetails(.novel, id: 42, access: access)
  #expect(details.isBookmarked)
  #expect(details.visibility == .publicOnly)
  #expect(details.tags.filter(\.registered).map(\.name) == ["猫"])
  let tags = try await client.bookmarkTags(
    .artwork, userID: 50, visibility: .privateOnly, access: access)
  #expect(tags.items.first?.count == 4)
  _ = try await client.novels(.bookmarks(userID: 50, isPrivate: true, tag: "猫 + 犬"), access: access)
  try await client.setNovelBookmark(
    true, novelID: 42, visibility: .publicOnly,
    tags: ["猫", " 犬 + 鳥 ", "猫", ""], access: access)
}
