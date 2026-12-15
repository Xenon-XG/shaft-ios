import Foundation

public struct Artwork: Codable, Hashable, Identifiable, Sendable {
  public let id: Int64
  public let title: String
  public let creator: String
  public let thumbnail: URL?
  public let pages: [ArtworkPage]
  public let pageCount: Int
  public let caption: String
  public let tags: [String]
  public let isBookmarked: Bool
  public let kind: ArtworkKind?
  public let creatorID: Int64?
  public let series: WorkSeries?
  public let isAI: Bool?
  public internal(set) var tagTranslations: [String: [String]]? = nil

  public internal(set) var coverWidth: Int? = nil
  public internal(set) var coverHeight: Int? = nil
  public internal(set) var uncroppedThumbnail: URL? = nil

  public var galleryRatio: Double {
    GalleryLayout.imageRatio(width: coverWidth ?? pages.first?.width, height: coverHeight ?? pages.first?.height)
  }

  public var pixivURL: URL {
    URL(string: "https://www.pixiv.net/artworks/\(id)")!
  }

  public static func id(from text: String) -> Int64? {
    if let number = Int64(text), number > 0 { return number }
    guard let url = URL(string: text), url.scheme == "https",
      url.host == "www.pixiv.net" || url.host == "pixiv.net",
      url.pathComponents.dropLast().last == "artworks",
      let number = Int64(url.lastPathComponent), number > 0
    else { return nil }
    return number
  }

}

public enum ArtworkKind: String, Codable, Sendable {
  case illustration = "illust"
  case manga
  case animation = "ugoira"

  init?(webType: Int?) {
    switch webType {
    case 0: self = .illustration
    case 1: self = .manga
    case 2: self = .animation
    default: return nil
    }
  }
}

public enum ArtworkCategory: String, CaseIterable, Sendable {
  case illustration = "illust"
  case manga
}

public struct ArtworkPage: Codable, Hashable, Sendable {
  public let image: URL
  public let original: URL?
  public let width: Int?
  public let height: Int?
}

public enum Ranking: String, CaseIterable, Sendable {
  case daily, weekly, monthly

  var appMode: String {
    switch self {
    case .daily: "day"
    case .weekly: "week"
    case .monthly: "month"
    }
  }
}

public enum RestrictedRanking: String, CaseIterable, Sendable {
  case daily = "day_r18"
  case weekly = "week_r18"
  case male = "day_male_r18"
  case female = "day_female_r18"
  case ai = "day_r18_ai"
}

public enum ArtworkFeed: Hashable, Sendable {
  case recommendations
  case latest(ArtworkCategory)
  case ranking(Ranking, category: ArtworkCategory = .illustration, date: String? = nil)
  case search(String, category: ArtworkCategory? = nil, options: SearchOptions = .init())
  case bookmarks(userID: Int64, isPrivate: Bool, tag: String? = nil)
  case creator(Int64, ArtworkCategory)
  case following(WorkVisibility)
  case related(Int64)
}

public struct FeedBatch<Item: Sendable>: Sendable {
  public let items: [Item]
  public let next: PageCursor?

  public func filtering(_ include: (Item) -> Bool) -> Self {
    Self(items: items.filter(include), next: next)
  }
}

public typealias ArtworkBatch = FeedBatch<Artwork>

extension FeedBatch where Item == Artwork {
  public var artworks: [Artwork] { items }
}

public enum PageCursor: Hashable, Sendable {
  case app(URL)
  case web(Int)
  case shaft(URL)
  case history(Int64, ShaftHistoryQuery, String)
  case plaza(UUID, ShaftPlazaQuery, Int64)
}

extension URL {
  func isSecure(on host: String) -> Bool {
    scheme?.lowercased() == "https" && self.host?.lowercased() == host
      && user == nil && password == nil && (port == nil || port == 443)
  }

  var pixivImage: URL? { isSecure(on: "i.pximg.net") ? self : nil }

  var pixivDisplayImage: URL? {
    if isSecure(on: "s.pximg.net"), path.hasPrefix("/common/images/") { return self }
    return pixivImage
  }
}

struct AppFeedResponse: Decodable {
  let illusts: [AppArtwork]
  let nextURL: URL?

  enum CodingKeys: String, CodingKey {
    case illusts
    case nextURL = "next_url"
  }
}

struct AppDetailResponse: Decodable {
  let illust: AppArtwork
}

struct AppArtwork: Decodable {
  struct Creator: Decodable {
    let id: WireID?
    let name: String?
  }
  struct Images: Decodable {
    let square_medium: URL?
    let medium: URL?
    let large: URL?
    let original: URL?

    var thumbnail: URL? { square_medium?.pixivImage ?? medium?.pixivImage }
    var display: URL? { large?.pixivImage ?? medium?.pixivImage ?? original?.pixivImage }
  }
  struct SinglePage: Decodable { let original_image_url: URL? }
  struct Page: Decodable { let image_urls: Images? }

  let id: Int64
  let title: String?
  let type: String?
  let user: Creator?
  let image_urls: Images?
  let caption: String?
  let tags: [AppWorkTag]?
  let width: Int?
  let height: Int?
  let page_count: Int?
  let meta_single_page: SinglePage?
  let meta_pages: [Page]?
  let x_restrict: Int?
  let sanity_level: Int?
  let visible: Bool?
  let is_muted: Bool?
  let is_bookmarked: Bool?
  let series: WorkSeries?
  let illust_ai_type: Int?

  var artwork: Artwork? { artwork(assumingBookmarked: nil) }

  func artwork(assumingBookmarked bookmark: Bool?) -> Artwork? {
    guard x_restrict == 0, (sanity_level ?? 0) <= 4 else { return nil }
    return makeArtwork(assumingBookmarked: bookmark)
  }

  var restrictedRankingArtwork: Artwork? {
    guard x_restrict == 1 else { return nil }
    return makeArtwork(assumingBookmarked: nil)
  }

  private func makeArtwork(assumingBookmarked bookmark: Bool?) -> Artwork? {
    guard id > 0, let title, !title.isEmpty, visible != false, is_muted != true,
      let thumbnail = image_urls?.thumbnail ?? image_urls?.display
    else { return nil }

    var pages = (meta_pages ?? []).compactMap { page -> ArtworkPage? in
      guard let image = page.image_urls?.display else { return nil }
      return ArtworkPage(
        image: image, original: page.image_urls?.original?.pixivImage,
        width: nil, height: nil)
    }
    if pages.isEmpty {
      pages = [
        ArtworkPage(
          image: image_urls?.display ?? thumbnail,
          original: meta_single_page?.original_image_url?.pixivImage,
          width: width, height: height)
      ]
    }
    return Artwork(
      id: id, title: title, creator: user?.name ?? "", thumbnail: thumbnail,
      pages: pages, pageCount: max(page_count ?? 1, pages.count),
      caption: caption ?? "", tags: tags?.compactMap(\.name) ?? [],
      isBookmarked: bookmark ?? is_bookmarked ?? false,
      kind: type.flatMap(ArtworkKind.init(rawValue:)),
      creatorID: user?.id?.value,
      series: series.flatMap { $0.id > 0 && !$0.title.isEmpty ? $0 : nil },
      isAI: illust_ai_type.map { $0 == 2 }, tagTranslations: AppWorkTag.translations(tags),
      coverWidth: width, coverHeight: height, uncroppedThumbnail: image_urls?.medium?.pixivImage)
  }
}

struct WebResponse<Body: Decodable>: Decodable {
  let error: Bool
  let body: Body?
}

struct WebSearch: Decodable {
  struct Results: Decodable {
    let data: [WebThumbnail]
    let total: Int
    let lastPage: Int?
  }
  let illustManga: Results?
  let illust: Results?
  let manga: Results?

  var results: Results? { illustManga ?? illust ?? manga }
}

struct WebThumbnail: Decodable {
  let id: String?
  let title: String?
  let userName: String?
  let userId: WireID?
  let illustType: Int?
  let aiType: Int?
  let url: URL?
  let pageCount: Int?
  let xRestrict: Int?
  let isMasked: Bool?
  let width: Int?
  let height: Int?

  var artwork: Artwork? {
    guard let id = id.flatMap(Int64.init), id > 0, let title, !title.isEmpty,
      let thumbnail = url?.pixivImage, xRestrict == 0, isMasked != true
    else { return nil }
    return Artwork(
      id: id, title: title, creator: userName ?? "", thumbnail: thumbnail,
      pages: [], pageCount: max(1, pageCount ?? 1),
      caption: "", tags: [], isBookmarked: false, kind: ArtworkKind(webType: illustType),
      creatorID: userId?.value, series: nil, isAI: aiType.map { $0 == 2 },
      coverWidth: width, coverHeight: height)
  }
}

struct WebRanking: Decodable {
  struct Entry: Decodable {
    let illust_id: Int64
    let title: String
    let user_name: String
    let user_id: WireID?
    let illust_type: Int?
    let url: URL?
    let illust_page_count: String?
    let width: Int?
    let height: Int?

    var artwork: Artwork? {
      guard illust_id > 0, let thumbnail = url?.pixivImage else { return nil }
      return Artwork(
        id: illust_id, title: title, creator: user_name, thumbnail: thumbnail,
        pages: [], pageCount: illust_page_count.flatMap(Int.init) ?? 1,
        caption: "", tags: [], isBookmarked: false, kind: ArtworkKind(webType: illust_type),
        creatorID: user_id?.value, series: nil, isAI: nil, coverWidth: width, coverHeight: height)
    }

    enum CodingKeys: String, CodingKey {
      case illust_id, title, user_name, user_id, illust_type, url, illust_page_count, width, height
    }

    init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      illust_id = try container.decode(Int64.self, forKey: .illust_id)
      title = try container.decode(String.self, forKey: .title)
      user_name = try container.decode(String.self, forKey: .user_name)
      user_id = try container.decodeIfPresent(WireID.self, forKey: .user_id)
      illust_type = (try? container.decode(WireID.self, forKey: .illust_type))
        .flatMap { Int(exactly: $0.value) }
      width = (try? container.decode(WireID.self, forKey: .width)).flatMap { Int(exactly: $0.value) }
      height = (try? container.decode(WireID.self, forKey: .height)).flatMap { Int(exactly: $0.value) }
      url = try container.decodeIfPresent(URL.self, forKey: .url)
      illust_page_count =
        (try? container.decode(String.self, forKey: .illust_page_count))
        ?? (try? container.decode(Int.self, forKey: .illust_page_count)).map(String.init)
    }
  }

  let contents: [Entry]
  let next: Int?

  enum CodingKeys: String, CodingKey { case contents, next }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    contents = try container.decode([Entry].self, forKey: .contents)
    // Pixiv uses false when this is the last page.
    next = try? container.decode(Int.self, forKey: .next)
  }
}

struct WebPage: Decodable {
  struct Images: Decodable {
    let regular: URL?
    let original: URL?
  }
  let width: Int?
  let height: Int?
  let urls: Images?

  var page: ArtworkPage? {
    guard let image = urls?.regular?.pixivImage ?? urls?.original?.pixivImage else {
      return nil
    }
    return ArtworkPage(
      image: image, original: urls?.original?.pixivImage,
      width: width, height: height)
  }
}

struct WebDetail: Decodable {
  let illustTitle: String
  let userName: String?
  let userId: WireID?
  let illustType: Int?
  let aiType: Int?
  let description: String?
  let pageCount: Int?
  let xRestrict: Int?
  let sl: Int?
  let width: Int?
  let height: Int?
  let urls: WebPage.Images?
  let tags: WebWorkTags?

  func artwork(id: Int64) -> Artwork? {
    guard xRestrict == 0, (sl ?? 0) <= 4,
      let page = WebPage(width: width, height: height, urls: urls).page
    else { return nil }
    return Artwork(
      id: id, title: illustTitle, creator: userName ?? "", thumbnail: page.image,
      pages: [page], pageCount: max(1, pageCount ?? 1),
      caption: description ?? "", tags: tags?.tags.map(\.tag) ?? [],
      isBookmarked: false, kind: ArtworkKind(webType: illustType),
      creatorID: userId?.value, series: nil, isAI: aiType.map { $0 == 2 },
      tagTranslations: tags?.translations)
  }
}
