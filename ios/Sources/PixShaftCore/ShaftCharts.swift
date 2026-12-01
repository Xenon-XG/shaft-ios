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
    case wallpaper

    fileprivate var path: String {
      switch self {
      case .bookmarks: "/api/v1/discover/most-bookmarked"
      case .views: "/api/v1/discover/most-viewed"
      case .trending: "/api/v1/trending/works"
      case .wallpaper: "/api/v1/discover/wallpapers"
      }
    }
  }

  public enum Wallpaper: String, CaseIterable, Sendable { case phone, desktop }

  public var chart = Chart.bookmarks
  public var content = Content.illustration
  public var window = Ranking.weekly
  public var wallpaper = Wallpaper.phone
  public var year = ""
  public var month = ""
  public var tag = ""
  public var keyword = ""
  public var aiVisibility = ContentFilter.AIVisibility.all

  public init() {}

  fileprivate var parameters: [(String, String)] {
    var parameters = [("limit", "30")]
    if chart != .wallpaper { parameters.append(("type", content.rawValue)) }
    switch chart {
    case .bookmarks:
      parameters.append(("restrict", "sfw"))
      if !year.isEmpty { parameters.append(("year", year)) }
      if !month.isEmpty { parameters.append(("month", month)) }
      if !tag.isEmpty { parameters.append(("tag", tag)) }
      if !keyword.isEmpty { parameters.append(("q", keyword)) }
      if content != .novel, aiVisibility != .all {
        parameters.append(("ai", aiVisibility.rawValue))
      }
    case .views:
      break
    case .trending:
      parameters += [("window", window.appMode), ("include_meta", "1"), ("sort", "bookmark")]
    case .wallpaper:
      parameters.append(("screen", wallpaper.rawValue))
    }
    return parameters
  }
}

public struct ShaftChartEntry: Identifiable, Sendable {
  public enum Work: Sendable {
    case artwork(Artwork)
    case novel(Novel)
  }

  public let id: Int64
  public let work: Work
  public let count: Int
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
    guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else {
      throw PixivError.invalidURL
    }
    parts.percentEncodedPath += query.chart.path
    parts.queryItems = query.parameters.map { URLQueryItem(name: $0.0, value: $0.1) }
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
    let result: ChartResponse = try client.decode(data)
    let items = result.items.compactMap { $0.entry(for: query) }
    let next = result.next_url.flatMap {
      $0 != url && sameChart($0, as: first) ? PageCursor.shaft($0) : nil
    }
    return FeedBatch(items: items, next: next)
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
