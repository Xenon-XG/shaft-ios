import Foundation

public enum BookmarkContent: String, Hashable, Sendable {
  case artwork = "illust"
  case novel

  var idField: String { rawValue + "_id" }
}

public struct BookmarkTag: Identifiable, Sendable {
  public let name: String
  public let count: Int?
  public let registered: Bool

  public var id: String { name }
}

public struct BookmarkDetails: Sendable {
  public let visibility: WorkVisibility?
  public let isBookmarked: Bool
  public let tags: [BookmarkTag]
}

extension PixivClient {
  public func bookmarkDetails(
    _ content: BookmarkContent, id: Int64, access: PixivAccess
  ) async throws -> BookmarkDetails {
    guard id > 0 else { throw PixivError.invalidURL }
    let url = Self.url(
      Self.appHost, path: "/v2/\(content.rawValue)/bookmark/detail",
      parameters: [(content.idField, String(id))])
    let result: AppBookmarkDetail = try await decode(fetch(request(url, access: access)))
    let detail = result.bookmark_detail
    return BookmarkDetails(
      visibility: detail.restrict.flatMap(WorkVisibility.init(rawValue:)),
      isBookmarked: detail.is_bookmarked ?? false, tags: (detail.tags ?? []).compactMap(\.tag))
  }

  public func bookmarkTags(
    _ content: BookmarkContent, userID: Int64, visibility: WorkVisibility,
    cursor: PageCursor? = nil, access: PixivAccess? = nil
  ) async throws -> FeedBatch<BookmarkTag> {
    guard let access else { throw PixivError.authenticationRequired }
    guard userID > 0 else { throw PixivError.invalidURL }
    let url = try appPageURL(
      path: "/v1/user/bookmark-tags/\(content.rawValue)",
      parameters: [("user_id", String(userID)), ("restrict", visibility.rawValue)],
      cursor: cursor)
    let result: AppBookmarkTags = try await decode(fetch(request(url, access: access)))
    return FeedBatch(
      items: (result.bookmark_tags ?? []).compactMap(\.tag),
      next: nextAppPage(result.next_url, after: url))
  }

  func writeBookmark(
    _ enabled: Bool, content: BookmarkContent, id: Int64, visibility: WorkVisibility,
    tags: [String], access: PixivAccess
  ) async throws {
    guard id > 0 else { throw PixivError.invalidURL }
    let path =
      enabled
      ? "/v2/\(content.rawValue)/bookmark/add" : "/v1/\(content.rawValue)/bookmark/delete"
    var fields = [(content.idField, String(id))]
    if enabled {
      fields.append(("restrict", visibility.rawValue))
      var seen = Set<String>()
      for tag in tags {
        let clean = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        if !clean.isEmpty, seen.insert(clean).inserted { fields.append(("tags[]", clean)) }
      }
    }
    var request = request(Self.url(Self.appHost, path: path), access: access)
    Self.setForm(fields, on: &request)
    _ = try await fetch(request)
  }
}

private struct AppBookmarkTag: Decodable {
  let name: String?
  let count: Int?
  let is_registered: Bool?

  var tag: BookmarkTag? {
    guard let name, !name.isEmpty else { return nil }
    return BookmarkTag(name: name, count: count, registered: is_registered ?? false)
  }
}

private struct AppBookmarkDetail: Decodable {
  struct Detail: Decodable {
    let is_bookmarked: Bool?
    let restrict: String?
    let tags: [AppBookmarkTag]?
  }
  let bookmark_detail: Detail
}

private struct AppBookmarkTags: Decodable {
  let bookmark_tags: [AppBookmarkTag]?
  let next_url: URL?
}
