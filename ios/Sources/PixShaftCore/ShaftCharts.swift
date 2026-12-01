import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public struct ShaftChartQuery: Hashable, Sendable {
  public enum Content: String, CaseIterable, Sendable {
    case illustration = "illust"
    case manga
    case novel
  }

  public enum Chart: String, CaseIterable, Sendable {
    case bookmarks
    case views
    case trending
    case recent
    case wallpaper
    case artists
    case trendingArtists
    case series

    fileprivate var path: String {
      switch self {
      case .bookmarks: "/api/v1/discover/most-bookmarked"
      case .views: "/api/v1/discover/most-viewed"
      case .trending: "/api/v1/trending/works"
      case .recent: "/api/v1/recent/works"
      case .wallpaper: "/api/v1/discover/wallpapers"
      case .artists: "/api/v1/discover/artists"
      case .trendingArtists: "/api/v1/trending/users"
      case .series: "/api/v1/discover/series"
      }
    }
  }

  public enum Wallpaper: String, CaseIterable, Sendable { case phone, desktop }
  public enum ArtistSort: String, CaseIterable, Sendable {
    case total
    case average = "avg"
  }

  public enum NovelLength: String, CaseIterable, Sendable {
    case all, short, medium, long
  }

  public var chart = Chart.bookmarks
  public var content = Content.illustration
  public var window = Ranking.weekly
  public var recentWindow: Ranking?
  public var wallpaper = Wallpaper.phone
  public var artistSort = ArtistSort.total
  public var year = ""
  public var month = ""
  public var tag = ""
  public var keyword = ""
  public var aiVisibility = ContentFilter.AIVisibility.all
  public var novelLength = NovelLength.all

  public init() {}

  fileprivate var parameters: [(String, String)] {
    var parameters = [("limit", "30")]
    if chart != .wallpaper && chart != .artists && chart != .trendingArtists {
      let type = chart == .series && content == .illustration ? Content.manga : content
      parameters.append(("type", type.rawValue))
    }
    switch chart {
    case .bookmarks:
      parameters.append(("restrict", "sfw"))
      if !year.isEmpty { parameters.append(("year", year)) }
      if !month.isEmpty { parameters.append(("month", month)) }
      if !tag.isEmpty { parameters.append(("tag", tag)) }
      if !keyword.isEmpty { parameters.append(("q", keyword)) }
      if content == .novel, novelLength != .all {
        parameters.append(("length", novelLength.rawValue))
      } else if content != .novel, aiVisibility != .all {
        parameters.append(("ai", aiVisibility.rawValue))
      }
    case .views, .series:
      break
    case .trending:
      parameters += [("window", window.appMode), ("include_meta", "1"), ("sort", "bookmark")]
    case .recent:
      if let recentWindow { parameters.append(("window", recentWindow.appMode)) }
    case .trendingArtists:
      parameters.append(("window", window.appMode))
    case .wallpaper:
      parameters.append(("screen", wallpaper.rawValue))
    case .artists:
      parameters.append(("sort", artistSort.rawValue))
    }
    return parameters
  }
}

public enum ShaftChartPeriod: String, Sendable {
  case years, months

  fileprivate func accepts(_ value: String) -> Bool {
    let pattern = self == .years ? #"^[0-9]{4}$"# : #"^[0-9]{4}-(0[1-9]|1[0-2])$"#
    return value.range(of: pattern, options: .regularExpression) == value.startIndex..<value.endIndex
  }
}

public struct ShaftChartPeriodBucket: Identifiable, Sendable {
  public let id: String
  public let count: Int
}

public struct ShaftChartEntry: Identifiable, Sendable {
  public enum Work: Sendable {
    case artwork(Artwork)
    case novel(Novel)
    case artist(Artist)
    case series(WorkSeries, kind: SeriesKind, creatorID: Int64?, cover: URL?, creator: String)
  }

  public let id: Int64
  public let work: Work
  public let count: Int
}

public struct ShaftDiscovery: Sendable {
  public let recommended: [Artwork]
  public let recent: [Artwork]
}

public struct ShaftCharts: Sendable {
  private let endpoint: URL
  private let client: PixivClient

  public init?(endpoint: String, client: PixivClient = PixivClient()) {
    let input = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
    guard var components = URLComponents(string: input),
      components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty,
      components.user == nil, components.password == nil,
      components.query == nil, components.fragment == nil,
      (1...65_535).contains(components.port ?? 443)
    else { return nil }
    components.scheme = "https"
    while components.percentEncodedPath.hasSuffix("/") {
      components.percentEncodedPath.removeLast()
    }
    guard let url = components.url else { return nil }
    self.endpoint = url
    self.client = client
  }

  public func feed(_ query: ShaftChartQuery, cursor: PageCursor? = nil) async throws
    -> FeedBatch<ShaftChartEntry>
  {
    let (data, url, first) = try await fetchPage(
      path: query.chart.path, parameters: query.parameters, cursor: cursor)
    let items: [ShaftChartEntry]
    let next: URL?
    switch query.chart {
    case .artists:
      let result: ArtistChartResponse = try client.decode(data)
      items = (result.user_previews ?? []).compactMap { $0.entry(sort: query.artistSort) }
      next = result.next_url
    case .trendingArtists:
      let result: TrendingArtistChartResponse = try client.decode(data)
      items = result.items.compactMap(\.entry)
      next = result.next_url
    case .series:
      let result: SeriesChartResponse = try client.decode(data)
      let kind: SeriesKind = query.content == .novel ? .novel : .manga
      items = (result.items ?? []).compactMap { $0.entry(for: kind) }
      next = result.next_url
    default:
      let result: ChartResponse = try client.decode(data)
      items = result.items.compactMap { $0.entry(for: query) }
      next = result.next_url
    }
    return FeedBatch(items: items, next: nextPage(next, current: url, first: first))
  }

  public func discover() async throws -> ShaftDiscovery {
    let (data, _, _) = try await fetchPage(path: "/api/v1/discover", parameters: [], cursor: nil)
    let result: DiscoveryResponse = try client.decode(data)
    let query = ShaftChartQuery()
    func artworks(in shelf: DiscoveryResponse.Shelf?) -> [Artwork] {
      var seen = Set<Int64>()
      return (shelf?.items ?? []).compactMap { item in
        guard case .artwork(let artwork) = item.entry(for: query)?.work,
          seen.insert(artwork.id).inserted else { return nil }
        return artwork
      }
    }
    return ShaftDiscovery(recommended: artworks(in: result.site), recent: artworks(in: result.recent))
  }

  public func periods(
    _ period: ShaftChartPeriod, content: ShaftChartQuery.Content
  ) async throws -> [ShaftChartPeriodBucket] {
    let (data, _, _) = try await fetchPage(
      path: "/api/v1/discover/\(period.rawValue)",
      parameters: [("type", content.rawValue)], cursor: nil)
    let response: ChartPeriodResponse = try client.decode(data)
    let raw = period == .years ? response.years : response.months
    var seen = Set<String>()
    return (raw ?? []).compactMap { bucket in
      let value = period == .years ? bucket.year : bucket.month
      guard let value, period.accepts(value), seen.insert(value).inserted else { return nil }
      return ShaftChartPeriodBucket(id: value, count: max(0, bucket.count ?? 0))
    }.sorted { $0.id > $1.id }
  }

  public func tags(
    _ content: ShaftChartQuery.Content, keyword: String? = nil, cursor: PageCursor? = nil
  ) async throws -> FeedBatch<ShaftChartTag> {
    var parameters = [("type", content.rawValue), ("limit", "30")]
    if let keyword, !keyword.isEmpty { parameters.append(("q", keyword)) }
    let (data, url, first) = try await fetchPage(
      path: "/api/v1/discover/tags", parameters: parameters, cursor: cursor)
    let result: ChartTagResponse = try client.decode(data)
    return FeedBatch(
      items: (result.tags ?? []).filter { !$0.tag.isEmpty },
      next: nextPage(result.next_url, current: url, first: first))
  }

  private func fetchPage(path: String, parameters: [(String, String)], cursor: PageCursor?)
    async throws
    -> (Data, URL, URL)
  {
    guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
      throw PixivError.invalidURL
    }
    parts.percentEncodedPath += path
    if !parameters.isEmpty {
      parts.queryItems = parameters.map { URLQueryItem(name: $0.0, value: $0.1) }
    }
    guard let first = parts.url else { throw PixivError.invalidURL }
    let url: URL
    if let cursor {
      guard case .shaft(let next) = cursor, sameChart(next, as: first) else {
        throw PixivError.invalidURL
      }
      url = next
    } else {
      url = first
    }
    var request = URLRequest(url: url)
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let (data, response) = try await client.httpResponse(for: request)
    guard response.statusCode == 200 else { throw PixivError.http(response.statusCode) }
    return (data, url, first)
  }

  private func nextPage(_ next: URL?, current: URL, first: URL) -> PageCursor? {
    next.flatMap { $0 != current && sameChart($0, as: first) ? .shaft($0) : nil }
  }

  private func sameChart(_ destination: URL, as first: URL) -> Bool {
    guard destination.scheme?.lowercased() == "https",
      destination.host?.lowercased() == first.host?.lowercased(),
      (destination.port ?? 443) == (first.port ?? 443),
      destination.user == nil, destination.password == nil, destination.fragment == nil,
      destination.path == first.path
    else { return false }
    let required = URLComponents(url: first, resolvingAgainstBaseURL: false)?.queryItems ?? []
    let items = URLComponents(url: destination, resolvingAgainstBaseURL: false)?.queryItems ?? []
    if first.path.hasSuffix("/recent/works"),
      !required.contains(where: { $0.name == "window" }),
      items.contains(where: { $0.name == "window" }) { return false }
    return required.filter { $0.name != "limit" }.allSatisfy { item in
      items.filter { $0.name == item.name } == [item]
    }
  }
}

private struct ChartResponse: Decodable {
  struct Entry: Decodable {
    struct Bean: Decodable {
      let artwork: AppArtwork?
      let novel: AppNovel?

      init(from decoder: Decoder) throws {
        artwork = try? AppArtwork(from: decoder)
        novel = try? AppNovel(from: decoder)
      }
    }

    let target_id: Int64
    let bookmark_count: Int?
    let view_count: Int?
    let bean: Bean?

    func entry(for query: ShaftChartQuery) -> ShaftChartEntry? {
      let work: ShaftChartEntry.Work
      if query.chart != .wallpaper && query.content == .novel {
        guard let novel = bean?.novel?.novel(assumingBookmarked: false), novel.id == target_id
        else { return nil }
        work = .novel(novel)
      } else {
        guard let artwork = bean?.artwork?.artwork(assumingBookmarked: false),
          artwork.id == target_id
        else { return nil }
        work = .artwork(artwork)
      }
      let count = query.chart == .views ? view_count : bookmark_count
      return ShaftChartEntry(id: target_id, work: work, count: max(0, count ?? 0))
    }
  }

  let items: [Entry]
  let next_url: URL?
}

public struct ShaftChartTag: Decodable, Identifiable, Sendable {
  public let tag: String
  public let translated: String?
  public let count: Int?
  public var id: String { tag }
}

private struct ChartTagResponse: Decodable {
  let tags: [ShaftChartTag]?
  let next_url: URL?
}

private struct DiscoveryResponse: Decodable {
  struct Shelf: Decodable {
    let items: [ChartResponse.Entry]?
  }

  let site: Shelf?
  let recent: Shelf?
}

private struct ChartPeriodResponse: Decodable {
  struct Bucket: Decodable {
    let year: String?
    let month: String?
    let count: Int?
  }

  let years: [Bucket]?
  let months: [Bucket]?
}

private struct TrendingArtistChartResponse: Decodable {
  struct Item: Decodable {
    struct Profile: Decodable {
      let name: String?
      let account: String?
      let avatar_url: URL?
    }

    let target_id: Int64
    let follow_count: Int?
    let meta: Profile?

    var entry: ShaftChartEntry? {
      guard target_id > 0, let meta,
        let name = meta.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty
      else { return nil }
      let artist = Artist(
        id: target_id, name: name, handle: meta.account,
        avatar: meta.avatar_url?.pixivDisplayImage, isFollowed: nil)
      return ShaftChartEntry(id: target_id, work: .artist(artist), count: max(0, follow_count ?? 0))
    }
  }

  let items: [Item]
  let next_url: URL?
}

private struct ArtistChartResponse: Decodable {
  struct Preview: Decodable {
    let user: AppArtist?
    let total_bookmarks: Int?
    let work_count: Int?

    func entry(sort: ShaftChartQuery.ArtistSort) -> ShaftChartEntry? {
      guard let artist = user?.artist else { return nil }
      let publicProfile = Artist(
        id: artist.id, name: artist.name, handle: artist.handle,
        avatar: artist.avatar, isFollowed: nil)
      let total = max(0, total_bookmarks ?? 0)
      let count = sort == .average ? total / max(1, work_count ?? 1) : total
      return ShaftChartEntry(id: artist.id, work: .artist(publicProfile), count: count)
    }
  }

  let user_previews: [Preview]?
  let next_url: URL?
}

private struct SeriesChartResponse: Decodable {
  struct Item: Decodable {
    let series_id: Int64
    let title: String?
    let total_bookmarks: Int?
    let user: AppArtist?
    let cover_bean: ChartResponse.Entry.Bean?

    func entry(for kind: SeriesKind) -> ShaftChartEntry? {
      guard series_id > 0, let title, !title.isEmpty else { return nil }
      let cover: URL?
      if kind == .novel {
        guard let novel = cover_bean?.novel?.novel else { return nil }
        cover = novel.cover
      } else {
        guard let manga = cover_bean?.artwork?.artwork else { return nil }
        cover = manga.thumbnail
      }
      let series = WorkSeries(id: series_id, title: title)
      return ShaftChartEntry(
        id: series_id,
        work: .series(
          series, kind: kind, creatorID: user?.id?.value, cover: cover,
          creator: user?.name ?? ""),
        count: max(0, total_bookmarks ?? 0))
    }
  }

  let items: [Item]?
  let next_url: URL?
}
