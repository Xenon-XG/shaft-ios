import Foundation

public enum TrendingContent: String, CaseIterable, Sendable {
  case illustration = "illust"
  case novel
}

public struct TrendingTag: Hashable, Identifiable, Sendable {
  public let name: String
  public let translation: String?
  public let cover: URL?
  public var id: String { name }
}

public struct SpotlightArticle: Hashable, Identifiable, Sendable {
  public let id: Int64
  public let title: String
  public let image: URL?
  public let url: URL
  public let date: String?
}

private struct AppTrendingPage: Decodable {
  struct Entry: Decodable {
    let tag: String?
    let translated_name: String?
    let illust: AppArtwork?

    var displayed: TrendingTag? {
      guard let tag, !tag.isEmpty else { return nil }
      return TrendingTag(name: tag, translation: translated_name, cover: illust?.artwork?.thumbnail)
    }
  }

  let trend_tags: [Entry]
  let next_url: URL?
}

private struct AppSpotlightPage: Decodable {
  struct Entry: Decodable {
    let id: Int64
    let title: String?
    let pure_title: String?
    let thumbnail: URL?
    let article_url: URL?
    let publish_date: String?

    var displayed: SpotlightArticle? {
      guard id > 0, let name = pure_title ?? title, !name.isEmpty, let url = article_url,
        url.isSecure(on: "www.pixivision.net") || url.isSecure(on: "pixivision.net")
      else { return nil }
      return SpotlightArticle(
        id: id, title: name, image: thumbnail?.pixivDisplayImage,
        url: url, date: publish_date)
    }
  }

  let spotlight_articles: [Entry]
  let next_url: URL?
}

extension PixivClient {
  public func trendingTags(
    _ content: TrendingContent, cursor: PageCursor? = nil, access: PixivAccess? = nil
  ) async throws -> FeedBatch<TrendingTag> {
    guard let access else { throw PixivError.authenticationRequired }
    let url = try appPageURL(
      path: "/v1/trending-tags/\(content.rawValue)",
      parameters: [("filter", "for_ios"), ("include_translated_tag_results", "true")],
      cursor: cursor)
    let result: AppTrendingPage = try await decode(fetch(request(url, access: access)))
    return FeedBatch(
      items: result.trend_tags.compactMap(\.displayed),
      next: nextAppPage(result.next_url, after: url))
  }

  public func spotlight(
    _ category: ArtworkCategory, cursor: PageCursor? = nil, access: PixivAccess? = nil
  ) async throws -> FeedBatch<SpotlightArticle> {
    guard let access else { throw PixivError.authenticationRequired }
    let url = try appPageURL(
      path: "/v1/spotlight/articles",
      parameters: [("filter", "for_ios"), ("category", category.rawValue)],
      cursor: cursor)
    let result: AppSpotlightPage = try await decode(fetch(request(url, access: access)))
    return FeedBatch(
      items: result.spotlight_articles.compactMap(\.displayed),
      next: nextAppPage(result.next_url, after: url))
  }
}
