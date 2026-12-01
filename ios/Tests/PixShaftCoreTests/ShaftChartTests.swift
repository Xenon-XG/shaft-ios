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

@Test func shaftRecentAndTrendingArtistsUseTheirOwnPeriodsAndIgnoreAccountState() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    let body: String
    switch url.path {
    case "/api/v1/recent/works":
      #expect(query.contains(URLQueryItem(name: "type", value: "novel")))
      if !query.contains(URLQueryItem(name: "window", value: "day")) {
        #expect(!query.contains { $0.name == "window" })
      }
      body = #"{"items":[],"next_url":"https://example.test/api/v1/recent/works?type=novel&window=day&offset=30"}"#
    case "/api/v1/trending/users":
      #expect(query.contains(URLQueryItem(name: "window", value: "month")))
      #expect(!query.contains { $0.name == "type" })
      body = #"""
        {"items":[
          {"target_id":3,"follow_count":49,"meta":{"name":"Artist","account":"artist","avatar_url":"https://i.pximg.net/artist.jpg"}},
          {"target_id":5,"follow_count":20,"meta":null}
        ]}
        """#
    default: throw URLError(.unsupportedURL)
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
  }
  let charts = try #require(ShaftCharts(endpoint: "https://example.test", client: client))
  var query = ShaftChartQuery()
  query.chart = .recent
  query.content = .novel
  let live = try await charts.feed(query)
  #expect(live.next == nil)
  query.recentWindow = .daily
  let byDay = try await charts.feed(query)
  let cursor = try #require(byDay.next)
  query.recentWindow = nil
  await #expect(throws: PixivError.invalidURL) {
    try await charts.feed(query, cursor: cursor)
  }

  query.chart = .trendingArtists
  query.window = .monthly
  let artists = try await charts.feed(query)
  #expect(artists.items.map(\.count) == [49])
  let row = try #require(artists.items.first?.work)
  if case .artist(let artist) = row {
    #expect(artist.id == 3)
    #expect(artist.handle == "artist")
    #expect(artist.avatar?.host == "i.pximg.net")
    #expect(artist.isFollowed == nil)
  } else {
    Issue.record("Expected a trending artist")
  }
}

@Test func shaftCalendarDirectoriesValidateBucketsAndLengthFiltersAreNovelOnly() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let body: String
    switch url.path {
    case "/api/v1/discover/years":
      #expect(query == [URLQueryItem(name: "type", value: "novel")])
      body = #"{"years":[{"year":"2022","count":31},{"year":"2026","count":84},{"year":"2026"},{"year":"xx"}]}"#
    case "/api/v1/discover/months":
      #expect(query == [URLQueryItem(name: "type", value: "manga")])
      body = #"{"months":[{"month":"2024-06","count":20},{"month":"2025-12","count":60},{"month":"2026-13"}]}"#
    case "/api/v1/discover/most-bookmarked":
      if query.contains(URLQueryItem(name: "type", value: "novel")) {
        #expect(query.contains(URLQueryItem(name: "length", value: "long")))
      } else {
        #expect(!query.contains { $0.name == "length" })
      }
      body = #"{"items":[]}"#
    default: throw URLError(.unsupportedURL)
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
  }
  let charts = try #require(ShaftCharts(endpoint: "https://example.test/", client: client))
  let years = try await charts.periods(.years, content: .novel)
  #expect(years.map(\.id) == ["2026", "2022"])
  #expect(years.map(\.count) == [84, 31])
  let months = try await charts.periods(.months, content: .manga)
  #expect(months.map(\.id) == ["2025-12", "2024-06"])

  var query = ShaftChartQuery()
  query.novelLength = .long
  _ = try await charts.feed(query)
  query.content = .novel
  _ = try await charts.feed(query)
}

@Test func shaftDiscoveryLoadsBothShelvesWithoutAccountStateAndKeepsOnlyValidArtworks() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    #expect(url.path == "/compat/api/v1/discover")
    #expect(url.query == nil)
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    let body = #"""
      {
        "site":{"items":[
          {"target_id":11,"bean":{"id":11,"title":"Site","x_restrict":0,"is_bookmarked":true,"image_urls":{"medium":"https://i.pximg.net/a.jpg"}}},
          {"target_id":11,"bean":{"id":11,"title":"Duplicate","x_restrict":0,"image_urls":{"medium":"https://i.pximg.net/a.jpg"}}},
          {"target_id":12,"bean":{"id":13,"title":"Wrong ID","x_restrict":0,"image_urls":{"medium":"https://i.pximg.net/b.jpg"}}}
        ]},
        "recent":{"items":[
          {"target_id":17,"bean":{"id":17,"title":"Recent","x_restrict":0,"image_urls":{"medium":"https://i.pximg.net/c.jpg"}}},
          {"target_id":18,"bean":{"id":18,"title":"Restricted","x_restrict":1,"image_urls":{"medium":"https://i.pximg.net/d.jpg"}}}
        ]}
      }
      """#
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
  }
  let charts = try #require(ShaftCharts(endpoint: "https://example.test/compat/", client: client))
  let overview = try await charts.discover()
  #expect(overview.recommended.map(\.id) == [11])
  #expect(overview.recommended.first?.isBookmarked == false)
  #expect(overview.recent.map(\.id) == [17])
}
