import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func signedInFanboxFeedKeepsItsSessionAndPaginationOnTheOfficialEndpoint() async throws {
  #expect(FanboxAccess(sessionCookieValue: "invalid; other=value") == nil)
  let access = try #require(FanboxAccess(sessionCookieValue: "fixture-session+/="))
  let transport = PixivClient { request in
    let url = try #require(request.url)
    #expect(url.host == "api.fanbox.cc")
    #expect(url.path == "/post.listHome")
    #expect(request.value(forHTTPHeaderField: "Cookie") == "FANBOXSESSID=fixture-session+/=")
    #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(request.value(forHTTPHeaderField: "Origin") == "https://www.fanbox.cc")
    let data: Data
    if url.query == "limit=20" {
      data = Data(#"""
        {"body":{"items":[{"id":"42","creatorId":"artist","hasAdultContent":false},
        {"id":"43","creatorId":"artist","hasAdultContent":true}],
        "nextUrl":"https://api.fanbox.cc/post.listHome?cursor=2"}}
        """#.utf8)
    } else {
      #expect(url.query == "cursor=2")
      data = Data(#"""
        {"body":{"items":[{"id":"44","creatorId":"artist","hasAdultContent":false}],
        "nextUrl":"https://other.example.test/post.listHome?cursor=3"}}
        """#.utf8)
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (data, response)
  }
  let first = try await transport.fanboxFollowing(access: access)
  #expect(first.items.map(\.id) == [42])
  let second = try await transport.fanboxFollowing(access: access, cursor: #require(first.next))
  #expect(second.items.map(\.id) == [44])
  #expect(second.next == nil)
  let invalid = try #require(URL(string: "https://other.example.test/post.listHome"))
  await #expect(throws: PixivError.invalidURL) {
    try await transport.fanboxFollowing(access: access, cursor: .app(invalid))
  }
}

@Test func fanboxRecognizesOfficialCreatorLinks() {
  #expect(FanboxCreator.identifier(from: "@sample-user") == "sample-user")
  #expect(FanboxCreator.identifier(from: "https://sample-user.fanbox.cc/posts/1") == "sample-user")
  #expect(
    FanboxCreator.identifier(from: "https://www.fanbox.cc/@sample-user/posts/1") == "sample-user")
  #expect(FanboxCreator.identifier(from: "https://fanbox.cc/posts/1") == nil)
  #expect(FanboxCreator.identifier(from: "https://not-fanbox.cc/sample-user") == nil)
}

@Test func comicCatalogPrefersOfficialMainImagesAndIgnoresUnrelatedBanners() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    #expect(url.host == "comic.pixiv.net")
    #expect(url.path == "/api/app/top/v8")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-comic")
    let body = #"""
      {"data":{"banners":[
        {"id":100,"image_url":"https://cdn.comic.pixiv.net/banner.jpg","url":"https://comic.pixiv.net/works/5"},
        {"id":101,"image_url":"https://cdn.comic.pixiv.net/banner.jpg","url":"https://example.com/works/5"}],
        "recent_updated_official_works":[{"id":5,"title":"Test","author":"Artist",
         "main_image_url":"https://cdn.comic.pixiv.net/main.jpg","thumbnail_image_url":"https://cdn.comic.pixiv.net/small.jpg"}]}}
      """#
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
  }
  let page = try await client.comicCatalog(
    access: PixivAccess(token: "test-comic", clientTime: "", clientHash: ""))
  #expect(page.banners.map(\.id) == [100])
  #expect(page.works.first?.image?.lastPathComponent == "main.jpg")
  #expect(page.works.first?.url.path == "/works/5")
}

@Test func fanboxPublicPostKeepsBlockOrderAndGuestComments() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    #expect(url.host == "api.fanbox.cc")
    #expect(request.value(forHTTPHeaderField: "Origin") == "https://www.fanbox.cc")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    #expect(query.contains(URLQueryItem(name: "postId", value: "12")))
    let body: String
    if url.path == "/post.info" {
      body = #"""
        {"body":{"post":{"id":"12","creatorId":"sample-user","hasAdultContent":false,
          "isRestricted":false,"coverImageUrl":"https://downloads.fanbox.cc/cover.png",
          "body":{"blocks":[
            {"type":"header","text":"作品"},
            {"type":"p","text":"🎨 Read","links":[{"offset":3,"length":4,"url":"https://www.pixiv.net/"},
              {"offset":1,"length":1,"url":"https://www.pixiv.net/"}]},
            {"type":"image","imageId":"one"},{"type":"image","imageId":"unknown"},
            {"type":"file","fileId":"pdf"},{"type":"url_embed","urlEmbedId":"bad"}],
          "imageMap":{"one":{"thumbnailUrl":"https://downloads.fanbox.cc/small.png", "originalUrl":"https://downloads.fanbox.cc/large.png"}},
          "fileMap":{"pdf":{"name":"notes.pdf","url":"https://downloads.fanbox.cc/notes.pdf"}},
          "urlEmbedMap":{"bad":{"url":"javascript:alert(1)"}}}}}}
        """#
    } else {
      #expect(url.path == "/post.getComments")
      body = #"""
        {"body":{"viewMode":"LOGIN_REQUIRED","commentList":{"items":[{"id":"1","body":"Nice",
           "user":{"name":"Viewer"},"replies":[{"id":"2","body":"Thanks"}]}]}}}
        """#
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
  }
  let post = try await client.fanboxPost(id: 12)
  #expect(post.image?.lastPathComponent == "cover.png")
  let content = post.content
  try #require(content.count == 4)
  guard case .text(let title, heading: true) = content[0],
    case .text(let paragraph, heading: false) = content[1],
    case .image(let preview, let original) = content[2],
    case .link(let filename, _) = content[3]
  else {
    Issue.record("Unexpected FANBOX content layout")
    return
  }
  #expect(String(title.characters) == "作品")
  let link = try #require(paragraph.runs.first { $0.link != nil })
  #expect(String(paragraph[link.range].characters) == "Read")
  #expect(link.link?.host == "www.pixiv.net")
  #expect(preview.lastPathComponent == "small.png")
  #expect(original.lastPathComponent == "large.png")
  #expect(filename == "notes.pdf")
  let comments = try await client.fanboxComments(for: post)
  #expect(comments.first?.author == "Viewer")
  #expect(comments.first?.responses.first?.body == "Thanks")
}

@Test func fanboxFallsBackToMetadataAndHonorsPostRestrictions() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    let status: Int
    let body: String
    switch url.path {
    case "/post.info":
      status = 403
      body = ""
    case "/post.get":
      status = 200
      body = #"""
        {"body":{"post":{"id":23,"creatorId":"sample-user","hasAdultContent":false,
          "isRestricted":true,"body":{"text":"Restricted"}}}}
        """#
    default:
      Issue.record("Unexpected request for restricted FANBOX post")
      throw PixivError.unexpectedResponse
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
  }
  let post = try await client.fanboxPost(id: 23)
  #expect(post.isRestricted == true)
  #expect(post.content.isEmpty)
  #expect(try await client.fanboxComments(for: post).isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PIXSHAFT_LIVE_TEST"] == "1"))
func liveGuestCanBrowseFanboxCreatorsAndPublicFeed() async throws {
  let client = PixivClient()
  let creators = try await client.fanboxRecommendations()
  let creator = try #require(creators.first)
  #expect(creator.url?.host == "www.fanbox.cc")
  let posts = try await client.fanboxPosts(creatorID: creator.id)
  let plans = try await client.fanboxPlans(creatorID: creator.id)
  #expect(!posts.isEmpty || !plans.isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PIXSHAFT_LIVE_TEST"] == "1"))
func liveGuestCanReadPublicFanboxPost() async throws {
  let client = PixivClient()
  let creators = try await client.fanboxRecommendations()
  for creator in creators.prefix(3) {
    let posts = try await client.fanboxPosts(creatorID: creator.id)
    for summary in posts.filter({ $0.isRestricted == false }).prefix(3) {
      let post = try await client.fanboxPost(id: summary.id)
      if !post.content.isEmpty {
        #expect(post.url?.host == "www.fanbox.cc")
        _ = try await client.fanboxComments(for: post)
        return
      }
    }
  }
  Issue.record("FANBOX recommendations supplied no public posts with readable content")
}
