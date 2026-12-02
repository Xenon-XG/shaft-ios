import Foundation

public struct WorkSeries: Codable, Hashable, Identifiable, Sendable {
  public let id: Int64
  public let title: String

  public init(id: Int64, title: String) {
    self.id = id
    self.title = title
  }

  private enum CodingKeys: String, CodingKey { case id, title }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decodeIfPresent(WireID.self, forKey: .id)?.value ?? 0
    title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
  }

  public func pixivURL(for kind: SeriesKind, creatorID: Int64? = nil) -> URL? {
    if kind == .novel {
      return PixivClient.url("www.pixiv.net", path: "/novel/series/\(id)")
    }
    guard let creatorID, creatorID > 0 else { return nil }
    return PixivClient.url("www.pixiv.net", path: "/user/\(creatorID)/series/\(id)")
  }
}

public enum SeriesKind: String, CaseIterable, Sendable {
  case manga, novel
}

public struct SeriesOverview: Decodable, Sendable {
  private let caption: String?
  private let user: AppArtwork.Creator?
  private let content_count: Int?
  private let series_work_count: Int?
  public let is_concluded: Bool?
  public let watchlist_added: Bool?

  public var description: String { caption ?? "" }
  public var creator: String { user?.name ?? "" }
  public var creatorID: Int64? { user?.id?.value }
  public var episodeCount: Int? { series_work_count ?? content_count }
}

public struct SeriesBatch<Episode: Sendable>: Sendable {
  public let overview: SeriesOverview?
  public let latestID: Int64?
  public let episodes: FeedBatch<Episode>
}

public struct TrackedSeries: Decodable, Identifiable, Sendable {
  public let id: Int64
  public let title: String?
  private let url: URL?
  private let user: AppArtwork.Creator?
  public let mask_text: String?
  public let published_content_count: Int?
  public let latest_content_id: Int64?
  public let last_published_content_datetime: String?

  public var descriptor: WorkSeries? {
    guard id > 0, let title, !title.isEmpty, mask_text?.isEmpty != false else { return nil }
    return WorkSeries(id: id, title: title)
  }

  public var cover: URL? { url?.pixivImage }
  public var creator: String { user?.name ?? "" }
  public var creatorID: Int64? { user?.id?.value }
}

struct AppMangaSeries: Decodable {
  let illust_series_detail: SeriesOverview?
  let illust_series_latest_illust: AppArtwork?
  let illusts: [AppArtwork]?
  let next_url: URL?
}

struct AppNovelSeries: Decodable {
  let novel_series_detail: SeriesOverview?
  let novel_series_latest_novel: AppNovel?
  let novels: [AppNovel]?
  let next_url: URL?
}

struct AppWatchlist: Decodable {
  let series: [TrackedSeries]
  let next_url: URL?
}
