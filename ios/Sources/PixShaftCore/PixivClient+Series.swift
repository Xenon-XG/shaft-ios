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

public struct ArtistSeriesQuery: Hashable, Sendable {
  public let artistID: Int64
  public let kind: SeriesKind

  public init(artistID: Int64, kind: SeriesKind) {
    self.artistID = artistID
    self.kind = kind
  }
}

public struct ArtistSeriesEntry: Identifiable, Sendable {
  public let series: WorkSeries
  public let count: Int?
  public let cover: URL?
  public var id: Int64 { series.id }
}

extension PixivClient {
  public func artistSeries(
    _ query: ArtistSeriesQuery, cursor: PageCursor? = nil, access: PixivAccess? = nil
  ) async throws -> FeedBatch<ArtistSeriesEntry> {
    guard let access else { throw PixivError.authenticationRequired }
    guard query.artistID > 0 else { throw PixivError.invalidURL }
    let type = query.kind == .manga ? "illust" : "novel"
    let url = try appPageURL(
      path: "/v1/user/\(type)-series",
      parameters: [("user_id", String(query.artistID))], cursor: cursor)
    let result: AppArtistSeries = try await decode(fetch(request(url, access: access)))
    let series = query.kind == .manga ? result.illust_series_details : result.novel_series_details
    return FeedBatch(
      items: (series ?? []).compactMap(\.entry),
      next: nextAppPage(result.next_url, after: url))
  }
}

private struct AppArtistSeries: Decodable {
  struct Entry: Decodable {
    let id: WireID?
    let title: String?
    let cover_image_urls: AppArtwork.Images?
    let series_work_count: Int?
    let content_count: Int?

    var entry: ArtistSeriesEntry? {
      guard let id = id?.value, id > 0, let title, !title.isEmpty else { return nil }
      return ArtistSeriesEntry(
        series: WorkSeries(id: id, title: title), count: series_work_count ?? content_count,
        cover: cover_image_urls?.display)
    }
  }

  let illust_series_details: [Entry]?
  let novel_series_details: [Entry]?
  let next_url: URL?
}
