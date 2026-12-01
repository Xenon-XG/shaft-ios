import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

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
