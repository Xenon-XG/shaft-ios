import Foundation

extension PixivClient {
  public func mangaSeries(
    _ series: WorkSeries, cursor: PageCursor? = nil, access: PixivAccess? = nil
  ) async throws -> SeriesBatch<Artwork> {
    guard let access else { throw PixivError.authenticationRequired }
    guard series.id > 0 else { throw PixivError.invalidURL }
    let url = try appPageURL(
      path: "/v1/illust/series", parameters: [("illust_series_id", String(series.id))],
      cursor: cursor)
    let result: AppMangaSeries = try await decode(fetch(request(url, access: access)))
    return SeriesBatch(
      overview: result.illust_series_detail,
      latestID: result.illust_series_latest_illust?.artwork?.id,
      episodes: FeedBatch(
        items: (result.illusts ?? []).compactMap(\.artwork),
        next: nextAppPage(result.next_url, after: url)))
  }

  public func novelSeries(
    _ series: WorkSeries, cursor: PageCursor? = nil, access: PixivAccess? = nil
  ) async throws -> SeriesBatch<Novel> {
    guard let access else { throw PixivError.authenticationRequired }
    guard series.id > 0 else { throw PixivError.invalidURL }
    let (path, parameters) = appNovelFeed(.series(series))
    let url = try appPageURL(path: path, parameters: parameters, cursor: cursor)
    let result: AppNovelSeries = try await decode(fetch(request(url, access: access)))
    return SeriesBatch(
      overview: result.novel_series_detail, latestID: result.novel_series_latest_novel?.novel?.id,
      episodes: FeedBatch(
        items: (result.novels ?? []).compactMap(\.novel),
        next: nextAppPage(result.next_url, after: url)))
  }

  public func watchlist(
    _ kind: SeriesKind, cursor: PageCursor? = nil, access: PixivAccess? = nil
  ) async throws -> FeedBatch<TrackedSeries> {
    guard let access else { throw PixivError.authenticationRequired }
    let url = try appPageURL(path: "/v1/watchlist/\(kind.rawValue)", parameters: [], cursor: cursor)
    let result: AppWatchlist = try await decode(fetch(request(url, access: access)))
    return FeedBatch(
      items: result.series.filter { $0.id > 0 },
      next: nextAppPage(result.next_url, after: url))
  }

  public func setWatching(
    _ enabled: Bool, series: WorkSeries, kind: SeriesKind, access: PixivAccess
  ) async throws {
    guard series.id > 0 else { throw PixivError.invalidURL }
    let action = enabled ? "add" : "delete"
    let url = Self.url(Self.appHost, path: "/v1/watchlist/\(kind.rawValue)/\(action)")
    var request = request(url, access: access)
    Self.setForm([("series_id", String(series.id))], on: &request)
    _ = try await fetch(request)
  }
}
