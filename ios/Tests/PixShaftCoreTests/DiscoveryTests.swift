import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func discoveryParsesTranslatedTagsAndKeepsSpotlightLinksOnPixivision() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fake-token")
    let body: String
    switch url.path {
    case "/v1/trending-tags/novel":
      #expect(query.contains(URLQueryItem(name: "include_translated_tag_results", value: "true")))
      body = #"{"trend_tags":[{"tag":"小説","translated_name":"小说"},{"tag":""}]}"#
    case "/v1/spotlight/articles":
      #expect(query.contains(URLQueryItem(name: "category", value: "manga")))
      body = #"""
        {"spotlight_articles":[
          {"id":22,"title":"<b>Article</b>","pure_title":"Article","article_url":"https://www.pixivision.net/en/a/22"},
          {"id":23,"title":"Wrong host","article_url":"https://example.test/en/a/23"}]}
        """#
    default:
      throw URLError(.unsupportedURL)
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
  }
  let access = PixivAccess(token: "fake-token", clientTime: "time", clientHash: "hash")
  let tags = try await client.trendingTags(.novel, access: access)
  #expect(tags.items.map(\.name) == ["小説"])
  #expect(tags.items.first?.translation == "小说")
  let articles = try await client.spotlight(.manga, access: access)
  #expect(articles.items.map(\.id) == [22])
  #expect(articles.items.first?.title == "Article")
}
