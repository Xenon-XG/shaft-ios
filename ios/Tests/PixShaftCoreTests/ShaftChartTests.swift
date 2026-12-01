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

@Test func chartArtistsAndSeriesUseDedicatedRoutesAndExposeRealTagNames() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let body: String
    switch url.path {
    case "/api/v1/discover/artists":
      #expect(query.contains(URLQueryItem(name: "sort", value: "avg")))
      body =
        #"{"user_previews":[{"user":{"id":3,"name":"Artist","is_followed":true},"total_bookmarks":1312,"work_count":30}]}"#
    case "/api/v1/discover/series":
      #expect(query.contains(URLQueryItem(name: "type", value: "manga")))
      body = #"""
        {"items":[{"series_id":22,"title":"Series","total_bookmarks":100,"user":{"id":3,"name":"Artist"},
        "cover_bean":{"id":8,"title":"Episode","x_restrict":0,"image_urls":{"medium":"https://i.pximg.net/icon.jpg"}}}]}
        """#
    case "/api/v1/discover/tags":
      #expect(query.contains(URLQueryItem(name: "q", value: "蓝")))
      body = #"{"tags":[{"tag":"ブルー","translated":"蓝","count":27}]}"#
    default: throw URLError(.unsupportedURL)
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
  }
  let charts = try #require(ShaftCharts(endpoint: "https://example.test", client: client))
  var query = ShaftChartQuery()
  query.chart = .artists
  query.artistSort = .average
  let artists = try await charts.feed(query)
  let artist = try #require(artists.items.first)
  #expect(artist.count == 43)
  if case .artist(let profile) = artist.work {
    #expect(profile.id == 3)
    #expect(profile.isFollowed == nil)
  } else {
    Issue.record("Expected an artist")
  }
  query.chart = .series
  let series = try await charts.feed(query)
  let firstSeries = try #require(series.items.first?.work)
  if case .series(let item, let kind, let id, let cover, _) = firstSeries {
    #expect(item.id == 22)
    #expect(kind == .manga)
    #expect(id == 3)
    #expect(cover?.lastPathComponent == "icon.jpg")
  } else {
    Issue.record("Expected a series")
  }
  let tags = try await charts.tags(.manga, keyword: "蓝")
  #expect(tags.items.first?.tag == "ブルー")
  #expect(tags.items.first?.translated == "蓝")
}
