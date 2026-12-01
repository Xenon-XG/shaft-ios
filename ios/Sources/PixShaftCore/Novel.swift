import Foundation

public struct Novel: Codable, Hashable, Identifiable, Sendable {
  public let id: Int64
  public let title: String
  public let creator: String
  public let cover: URL?
  public let caption: String
  public let tags: [String]
  public let textLength: Int?
  public let series: NovelSeries?
  public let isBookmarked: Bool

  public var pixivURL: URL { Self.pixivURL(id: id) }

  public static func pixivURL(id: Int64) -> URL {
    PixivClient.url("www.pixiv.net", path: "/novel/show.php", parameters: [("id", String(id))])
  }

  public static func id(from input: String) -> Int64? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if let id = Int64(text), id > 0 { return id }
    guard let url = URL(string: text),
      url.isSecure(on: "www.pixiv.net") || url.isSecure(on: "pixiv.net"),
      url.pathComponents.suffix(2) == ["novel", "show.php"],
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let identifiers = components.queryItems?.filter({ $0.name == "id" }),
      identifiers.count == 1, let value = identifiers.first?.value,
      let id = Int64(value), id > 0
    else { return nil }
    return id
  }
}

public struct NovelSeries: Codable, Hashable, Identifiable, Sendable {
  public let id: Int64
  public let title: String

  private enum CodingKeys: String, CodingKey { case id, title }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    id = try values.decodeIfPresent(WireID.self, forKey: .id)?.value ?? 0
    title = try values.decodeIfPresent(String.self, forKey: .title) ?? ""
  }

  public var pixivURL: URL {
    PixivClient.url("www.pixiv.net", path: "/novel/series/\(id)")
  }
}

public enum NovelFeed: Hashable, Sendable {
  case recommendations
  case latest
  case ranking(Ranking)
  case search(String)
  case bookmarks(userID: Int64, isPrivate: Bool)
  case series(NovelSeries)
}

public struct NovelDocument: Codable, Sendable {
  public let text: String
  public let imageURLs: [String: URL]
  public let previousID: Int64?
  public let nextID: Int64?

  public init(
    text: String, imageURLs: [String: URL] = [:], previousID: Int64? = nil,
    nextID: Int64? = nil
  ) {
    self.text = text
    self.imageURLs = imageURLs
    self.previousID = previousID
    self.nextID = nextID
  }

  public func blocks(pixivMarkup: Bool) -> [NovelBlock] {
    NovelMarkup.blocks(in: text, pixivMarkup: pixivMarkup)
  }
}

public struct NovelBlock: Equatable, Identifiable, Sendable {
  public enum Content: Equatable, Sendable {
    case paragraph([NovelText])
    case chapter(String)
    case pageBreak(Int)
    case jump(Int)
    case uploadedImage(String)
    case artwork(Int64, page: Int)
  }

  public let id: Int
  public let content: Content
}

public enum NovelText: Equatable, Sendable {
  case text(String)
  case ruby(String, String)
  case link(String, URL)
}

struct AppNovel: Decodable {
  struct Tag: Decodable { let name: String? }

  let id: Int64
  let title: String?
  let user: AppArtwork.Creator?
  let image_urls: AppArtwork.Images?
  let caption: String?
  let tags: [Tag]?
  let text_length: Int?
  let series: NovelSeries?
  let visible: Bool?
  let x_restrict: Int?
  let is_x_restricted: Bool?
  let is_muted: Bool?
  let is_bookmarked: Bool?

  var novel: Novel? {
    guard id > 0, let title, !title.isEmpty, visible != false,
      is_muted != true, is_x_restricted != true, x_restrict == 0 || x_restrict == nil
    else { return nil }
    return Novel(
      id: id, title: title, creator: user?.name ?? "", cover: image_urls?.display,
      caption: caption ?? "", tags: tags?.compactMap(\.name) ?? [], textLength: text_length,
      series: series.flatMap { $0.id > 0 && !$0.title.isEmpty ? $0 : nil },
      isBookmarked: is_bookmarked ?? false)
  }
}

struct AppNovels: Decodable {
  let novels: [AppNovel]
  let next_url: URL?
}

struct AppNovelDetail: Decodable {
  let novel: AppNovel
}

struct WebNovels: Decodable {
  struct Section: Decodable {
    let data: [WebNovelThumbnail]
    let lastPage: Int?
    let total: Int?
  }

  let novel: Section
}

struct WireID: Decodable {
  let value: Int64

  init(from decoder: Decoder) throws {
    let container = try decoder.singleValueContainer()
    if let string = try? container.decode(String.self), let value = Int64(string) {
      self.value = value
    } else {
      value = try container.decode(Int64.self)
    }
  }
}

struct WebNovelThumbnail: Decodable {
  struct Cover: Decodable { let urls: [String: URL]? }

  let id: WireID?
  let novelId: WireID?
  let title: String?
  let userName: String?
  let url: URL?
  let coverUrl: URL?
  let cover: Cover?
  let description: String?
  let tags: [String]?
  let xRestrict: Int?
  let isMasked: Bool?
  let textLength: Int?

  var novel: Novel? {
    guard let id = (novelId ?? id)?.value, id > 0, let title, !title.isEmpty,
      xRestrict == 0, isMasked != true
    else { return nil }
    let image = cover?.urls?["480mw"] ?? coverUrl ?? url ?? cover?.urls?["original"]
    return Novel(
      id: id, title: title, creator: userName ?? "", cover: image?.pixivImage,
      caption: description ?? "", tags: tags ?? [], textLength: textLength,
      series: nil, isBookmarked: false)
  }
}

struct NovelWireImage: Decodable {
  let novelImageId: WireID?
  let sl: Int?
  let urls: [String: URL]?
}

func novelImageURLs(from images: [String: NovelWireImage]?) -> [String: URL] {
  var result: [String: URL] = [:]
  for (key, image) in images ?? [:] {
    guard (image.sl ?? 0) <= 4,
      let url = ["1200x1200", "original", "480mw"]
        .compactMap({ image.urls?[$0]?.pixivImage }).first
    else { continue }
    result[image.novelImageId.map { String($0.value) } ?? key] = url
  }
  return result
}

struct NovelWireNavigation: Decodable {
  struct Episode: Decodable {
    let id: WireID?
    let novelId: WireID?

    var validID: Int64? {
      guard let value = (novelId ?? id)?.value, value > 0 else { return nil }
      return value
    }
  }

  let prevNovel: Episode?
  let nextNovel: Episode?
}

struct WebNovelDetail: Decodable {
  struct Tags: Decodable {
    struct Tag: Decodable { let tag: String }
    let tags: [Tag]
  }

  let id: WireID?
  let title: String?
  let userName: String?
  let coverUrl: URL?
  let description: String?
  let tags: Tags?
  let xRestrict: Int?
  let sl: Int?
  let content: String?
  let seriesNavData: NovelWireNavigation?
  let textEmbeddedImages: [String: NovelWireImage]?

  func novel(id: Int64) throws -> Novel {
    guard self.id?.value == id, let title, !title.isEmpty, xRestrict == 0, (sl ?? 0) <= 4
    else { throw PixivError.unavailable }
    return Novel(
      id: id, title: title, creator: userName ?? "", cover: coverUrl?.pixivImage,
      caption: description ?? "", tags: tags?.tags.map(\.tag) ?? [],
      textLength: content?.count, series: nil, isBookmarked: false)
  }

  func document(id: Int64) throws -> NovelDocument {
    _ = try novel(id: id)
    guard let content, !content.isEmpty else { throw PixivError.unexpectedResponse }
    return NovelDocument(
      text: content, imageURLs: novelImageURLs(from: textEmbeddedImages),
      previousID: seriesNavData?.prevNovel?.validID, nextID: seriesNavData?.nextNovel?.validID)
  }
}
