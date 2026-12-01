import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func chartReadsTheConfiguredServiceWithoutAccountStateAndValidatesPagination() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    #expect(url.host == "example.test")
    #expect(url.path == "/rank/api/v1/discover/most-bookmarked")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(query.contains(URLQueryItem(name: "restrict", value: "sfw")))
    #expect(query.contains(URLQueryItem(name: "year", value: "2024")))
    #expect(query.contains(URLQueryItem(name: "ai", value: "only")))
    let body: String
    if query.contains(URLQueryItem(name: "offset", value: "30")) {
      body =
        #"{"items":[],"next_url":"https://wrong.test/rank/api/v1/discover/most-bookmarked?type=illust&year=2024&restrict=sfw&ai=only&offset=60"}"#
    } else {
      body = #"""
        {"items":[
          {"target_id":5,"bookmark_count":120,"bean":{"id":5,"title":"Safe","x_restrict":0,"is_bookmarked":true,"image_urls":{"medium":"https://i.pximg.net/a.jpg"}}},
          {"target_id":6,"bookmark_count":110,"bean":{"id":6,"title":"Restricted","x_restrict":1,"image_urls":{"medium":"https://i.pximg.net/b.jpg"}}}],
         "next_url":"https://example.test/rank/api/v1/discover/most-bookmarked?type=illust&limit=30&year=2024&restrict=sfw&ai=only&offset=30"}
        """#
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
  }
  let charts = try #require(ShaftCharts(endpoint: "https://example.test/rank/", client: client))
  var query = ShaftChartQuery()
  query.year = "2024"
  query.aiVisibility = .only
  let first = try await charts.feed(query)
  #expect(first.items.map(\.count) == [120])
  let work = try #require(first.items.first?.work)
  if case .artwork(let selected) = work {
    #expect(!selected.isBookmarked)
  } else {
    Issue.record("Expected an artwork chart entry")
  }
  let next = try #require(first.next)
  let last = try await charts.feed(query, cursor: next)
  #expect(last.next == nil)
  let wrongQuery = try #require(
    URL(
      string:
        "https://example.test/rank/api/v1/discover/most-bookmarked?type=illust&year=2024&ai=only&offset=30"
    )
  )
  await #expect(throws: PixivError.invalidURL) {
    try await charts.feed(query, cursor: .shaft(wrongQuery))
  }
  #expect(ShaftCharts(endpoint: "http://example.test") == nil)
}
