import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func artistProfilesFollowersAndFollowedWorkUseTheExpectedRoutes() async throws {
  let client = socialClient()
  let profile = try await client.artist(id: 13, access: socialAccess)
  #expect(profile.artist.name == "Artist")
  #expect(profile.artist.isFollowed == false)
  #expect(profile.manga == 7)
  let followers = try await client.artists(.followers(13), access: socialAccess)
  #expect(followers.items.map(\.id) == [13])
  let feed = try await client.feed(.following(.privateOnly), access: socialAccess)
  #expect(feed.items.isEmpty)
  try await client.setArtistFollowed(true, id: 13, isPrivate: true, access: socialAccess)
  try await client.setArtistFollowed(false, id: 13, isPrivate: false, access: socialAccess)
}

@Test func commentThreadsUseWorkTypeAndParentWithEncodableText() async throws {
  let client = socialClient()
  let root = try await client.comments(CommentQuery(.illustration(42)), access: socialAccess)
  let parent = try #require(root.items.first)
  #expect(parent.creator?.id == 13)
  #expect(parent.hasReplies)
  #expect(parent.stamp?.host == "s.pximg.net")
  let replyQuery = CommentQuery(.novel(21), parent: parent.id)
  let replies = try await client.comments(replyQuery, access: socialAccess)
  #expect(replies.items.count == 0)
  try await client.postComment("祝好 + &", on: replyQuery, access: socialAccess)
  try await client.removeComment(id: parent.id, from: .illustration(42), access: socialAccess)
  await #expect(throws: PixivError.authenticationRequired) {
    try await client.comments(CommentQuery(.novel(21)))
  }
}

private let socialAccess = PixivAccess(token: "fake-token", clientTime: "time", clientHash: "hash")

private func socialClient() -> PixivClient {
  PixivClient { request in
    guard let url = request.url,
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
      parts.host == "app-api.pixiv.net",
      request.value(forHTTPHeaderField: "Authorization") == "Bearer fake-token"
    else { throw URLError(.unsupportedURL) }
    func value(_ name: String) -> String? {
      parts.queryItems?.first(where: { $0.name == name })?.value
    }
    let text: String
    let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) }
    switch parts.path {
    case "/v2/user/detail" where value("user_id") == "13":
      text = #"{"user":{"id":13,"name":"Artist","is_followed":false},"profile":{"total_manga":7}}"#
    case "/v1/user/follower" where value("user_id") == "13":
      text =
        #"{"user_previews":[{"user":{"id":"13","name":"Artist"}},{"is_muted":true,"user":{"id":9,"name":"Muted"}}]}"#
    case "/v2/illust/follow" where value("restrict") == "private":
      text = #"{"illusts":[]}"#
    case "/v1/user/follow/add"
    where request.httpMethod == "POST" && body == "user_id=13&restrict=private",
      "/v1/user/follow/delete" where request.httpMethod == "POST" && body == "user_id=13":
      text = "{}"
    case "/v3/illust/comments" where value("illust_id") == "42":
      text = #"""
        {"comments":[{"id":11,"user":{"id":13,"name":"Artist"},"comment":"Hello","has_replies":true,
          "stamp":{"stamp_url":"https://s.pximg.net/common/images/stamp/example.png"}}]}
        """#
    case "/v2/novel/comment/replies" where value("comment_id") == "11":
      text = #"{"comments":[]}"#
    case "/v1/novel/comment/add"
    where request.httpMethod == "POST"
      && body == "novel_id=21&comment=%E7%A5%9D%E5%A5%BD%20%2B%20%26&parent_comment_id=11",
      "/v1/illust/comment/delete" where request.httpMethod == "POST" && body == "comment_id=11":
      text = "{}"
    default:
      throw URLError(.unsupportedURL)
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(text.utf8), response)
  }
}
