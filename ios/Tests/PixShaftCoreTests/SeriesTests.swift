import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func mangaRanksKeepTheirCategoryAndHistoricalDate() async throws {
  let client = seriesClient()
  let signedIn = try await client.feed(
    .ranking(.weekly, category: .manga, date: "2026-08-21"), access: seriesAccess)
  let manga = try #require(signedIn.items.first)
  #expect(manga.kind == .manga)
  #expect(manga.creatorID == 13)
  #expect(manga.series?.id == 22)
  let guest = try await client.feed(.ranking(.daily, category: .manga, date: "2026-08-21"))
  #expect(guest.items.first?.kind == .manga)
}

@Test func mangaSeriesRetainsMetadataAndPaginatesEpisodes() async throws {
  let client = seriesClient()
  let latest = try await client.feed(.latest(.manga), access: seriesAccess)
  let series = try #require(latest.items.first?.series)
  let first = try await client.mangaSeries(series, access: seriesAccess)
  #expect(first.overview?.creatorID == 13)
  #expect(first.overview?.episodeCount == 2)
  #expect(first.overview?.watchlist_added == false)
  #expect(first.latestID == 515)
  #expect(series.pixivURL(for: .manga, creatorID: 13)?.path == "/user/13/series/22")
  let cursor = try #require(first.episodes.next)
  let next = try await client.mangaSeries(series, cursor: cursor, access: seriesAccess)
  #expect(next.episodes.items.map(\.id) == [515])
  #expect(next.episodes.next == nil)
}

@Test func watchlistRoutesSeparateMangaAndNovels() async throws {
  let client = seriesClient()
  let list = try await client.watchlist(.manga, access: seriesAccess)
  #expect(list.items.count == 2)
  #expect(list.items.last?.descriptor == nil)
  let series = try #require(list.items.first?.descriptor)
  try await client.setWatching(true, series: series, kind: .manga, access: seriesAccess)
  try await client.setWatching(false, series: series, kind: .novel, access: seriesAccess)
  await #expect(throws: PixivError.authenticationRequired) {
    try await client.watchlist(.novel)
  }
}

@Test func previouslySavedArtworkRemainsDecodable() throws {
  let older =
    #"{"id":123,"title":"Saved","creator":"Author","pages":[],"pageCount":1,"caption":"","tags":[],"isBookmarked":false}"#
  let artwork = try JSONDecoder().decode(Artwork.self, from: Data(older.utf8))
  #expect(artwork.id == 123)
  #expect(artwork.series == nil)
  #expect(artwork.kind == nil)
}

private let seriesAccess = PixivAccess(token: "fake-token", clientTime: "time", clientHash: "hash")
private let episode = """
  {"id":515,"title":"Episode","type":"manga","x_restrict":0,
   "user":{"id":"13","name":"Author"},"series":{"id":22,"title":"Comic"},
   "image_urls":{"large":"https://i.pximg.net/cover.jpg"}}
  """

private func seriesClient() -> PixivClient {
  PixivClient { request in
    guard let url = request.url,
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { throw URLError(.unsupportedURL) }
    let authorized = request.value(forHTTPHeaderField: "Authorization") == "Bearer fake-token"
    func query(_ key: String) -> String? {
      parts.queryItems?.first(where: { $0.name == key })?.value
    }
    let text: String
    switch (parts.host, parts.path) {
    case ("app-api.pixiv.net", "/v1/illust/ranking")
    where authorized && query("mode") == "week_manga" && query("date") == "2026-08-21":
      text = #"{"illusts":["# + episode + "]}"
    case ("www.pixiv.net", "/ranking.php")
    where !authorized && query("mode") == "daily" && query("date") == "20260821"
      && query("content") == "manga":
      text = #"""
        {"contents":[{"illust_id":515,"title":"Episode","user_name":"Author","illust_type":"1",
        "url":"https://i.pximg.net/cover.jpg"}],"next":false}
        """#
    case ("app-api.pixiv.net", "/v1/illust/new")
    where authorized && query("content_type") == "manga":
      text = #"{"illusts":["# + episode + "]}"
    case ("app-api.pixiv.net", "/v1/illust/series")
    where authorized && query("illust_series_id") == "22":
      if query("last_order") == "1" {
        text = #"{"illusts":["# + episode + "]}"
      } else {
        text = """
          {"illust_series_detail":{"user":{"id":13,"name":"Author"},"series_work_count":2,"watchlist_added":false},
           "illust_series_latest_illust":\(episode),"illusts":[],
           "next_url":"https://app-api.pixiv.net/v1/illust/series?illust_series_id=22&last_order=1"}
          """
      }
    case ("app-api.pixiv.net", "/v1/watchlist/manga") where authorized:
      text = #"""
        {"series":[{"id":22,"title":"Comic","latest_content_id":515,"user":{"id":13}},
                   {"id":23,"title":"","mask_text":"Unavailable"}]}
        """#
    case ("app-api.pixiv.net", "/v1/watchlist/manga/add"),
      ("app-api.pixiv.net", "/v1/watchlist/novel/delete"):
      guard authorized, request.httpMethod == "POST",
        request.httpBody == Data("series_id=22".utf8)
      else { throw URLError(.unsupportedURL) }
      text = "{}"
    default:
      throw URLError(.unsupportedURL)
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(text.utf8), response)
  }
}

@Test func artistSeriesUsesTheCorrectCollectionsAndRequiresAnAccount() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    #expect(url.query == "user_id=44")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fake-token")
    let body: String
    switch url.path {
    case "/v1/user/illust-series":
      body =
        #"{"illust_series_details":[{"id":7,"title":"Manga","series_work_count":2,"cover_image_urls":{"medium":"https://i.pximg.net/cover.jpg"}}]}"#
    case "/v1/user/novel-series":
      body = #"{"novel_series_details":[{"id":8,"title":"Novel","content_count":3}]}"#
    default: throw URLError(.unsupportedURL)
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
  }
  let access = PixivAccess(token: "fake-token", clientTime: "time", clientHash: "hash")
  let mangaQuery = ArtistSeriesQuery(artistID: 44, kind: .manga)
  await #expect(throws: PixivError.authenticationRequired) {
    try await client.artistSeries(mangaQuery)
  }
  let manga = try await client.artistSeries(mangaQuery, access: access)
  let novel = try await client.artistSeries(
    ArtistSeriesQuery(artistID: 44, kind: .novel), access: access)
  #expect(manga.items.first?.series.title == "Manga")
  #expect(manga.items.first?.cover?.lastPathComponent == "cover.jpg")
  #expect(novel.items.first?.series.id == 8)
  #expect(novel.items.first?.count == 3)
}
