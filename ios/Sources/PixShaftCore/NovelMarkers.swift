import Foundation

public struct MarkedNovel: Identifiable, Sendable {
  public let novel: Novel
  public let page: Int
  public var id: Int64 { novel.id }
}

extension PixivClient {
  public func novelMarkers(cursor: PageCursor? = nil, access: PixivAccess? = nil)
    async throws -> FeedBatch<MarkedNovel>
  {
    guard let access else { throw PixivError.authenticationRequired }
    let url = try appPageURL(path: "/v2/novel/markers", parameters: [], cursor: cursor)
    let result: AppNovelMarkers = try await decode(fetch(request(url, access: access)))
    return FeedBatch(
      items: (result.marked_novels ?? []).compactMap(\.marker),
      next: nextAppPage(result.next_url, after: url))
  }

  public func setNovelMarker(page: Int?, novelID: Int64, access: PixivAccess) async throws {
    guard novelID > 0, page.map({ $0 > 0 }) != false else { throw PixivError.invalidURL }
    let url = Self.url(Self.appHost, path: "/v1/novel/marker/\(page == nil ? "delete" : "add")")
    var fields = [("novel_id", String(novelID))]
    if let page { fields.append(("page", String(page))) }
    var request = request(url, access: access)
    Self.setForm(fields, on: &request)
    _ = try await fetch(request)
  }
}

struct WireNovelMarker: Decodable {
  let page: Int?

  var validPage: Int? {
    guard let page, page > 0 else { return nil }
    return page
  }
}

private struct AppNovelMarkers: Decodable {
  struct Entry: Decodable {
    let novel: AppNovel?
    let novel_marker: WireNovelMarker?

    var marker: MarkedNovel? {
      guard let novel = novel?.novel, let page = novel_marker?.validPage else { return nil }
      return MarkedNovel(novel: novel, page: page)
    }
  }
  let marked_novels: [Entry]?
  let next_url: URL?
}
