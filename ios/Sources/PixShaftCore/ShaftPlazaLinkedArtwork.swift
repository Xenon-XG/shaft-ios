import Foundation

struct ShaftPlazaLinkedArtwork: Codable, Sendable {
  struct Work: Codable, Sendable {
    struct Images: Codable, Sendable {
      let medium: URL?
      let large: URL?
      var display: URL? { large?.pixivImage ?? medium?.pixivImage }
    }

    struct Page: Codable, Sendable { let image_urls: Images? }
    struct Creator: Codable, Sendable { let id: Int64?; let name: String? }
    struct Tag: Codable, Sendable { let name: String? }

    let id: Int64
    let title: String?
    let type: String?
    let image_urls: Images?
    let meta_pages: [Page]?
    let user: Creator?
    let page_count: Int?
    let width: Int?
    let height: Int?
    let x_restrict: Int?
    let sanity_level: Int?
    let illust_ai_type: Int?
    let visible: Bool?
    let is_muted: Bool?
    let tags: [Tag]?

    init?(_ artwork: Artwork, for reference: ShaftPlazaDraft.Reference) {
      guard artwork.id == reference.id, reference.kind == .illustration || reference.kind == .manga,
        artwork.kind == (reference.kind == .manga ? .manga : .illustration),
        let first = artwork.pages.first, let main = first.image.pixivImage
      else { return nil }
      id = artwork.id
      title = String(artwork.title.prefix(256))
      type = reference.kind.rawValue
      image_urls = Images(medium: artwork.thumbnail?.pixivImage ?? main, large: main)
      meta_pages = artwork.pages.prefix(9).compactMap { page in
        guard let image = page.image.pixivImage else { return nil }
        return Page(image_urls: Images(medium: image, large: image))
      }
      user = Creator(id: artwork.creatorID, name: String(artwork.creator.prefix(256)))
      page_count = artwork.pageCount
      width = first.width
      height = first.height
      x_restrict = 0
      sanity_level = nil
      illust_ai_type = artwork.isAI.map { $0 ? 2 : 1 }
      visible = true
      is_muted = nil
      tags = artwork.tags.prefix(40).map { Tag(name: String($0.prefix(160))) }
    }

    var artwork: Artwork? {
      guard id > 0, let kind = type.flatMap(ArtworkKind.init(rawValue:)),
        kind == .illustration || kind == .manga,
        x_restrict == 0, (sanity_level ?? 0) <= 4, visible != false, is_muted != true,
        let title, !title.isEmpty, let cover = image_urls?.display
      else { return nil }
      let links = (meta_pages ?? []).prefix(9).compactMap { $0.image_urls?.display }
      let pages = (links.isEmpty ? [cover] : links).enumerated().map { index, image in
        ArtworkPage(image: image, original: nil, width: index == 0 ? width : nil, height: index == 0 ? height : nil)
      }
      return Artwork(
        id: id, title: title, creator: user?.name ?? "", thumbnail: cover,
        pages: pages, pageCount: max(page_count ?? 0, pages.count), caption: "",
        tags: (tags ?? []).compactMap(\.name), isBookmarked: false, kind: kind,
        creatorID: user?.id, series: nil, isAI: illust_ai_type.map { $0 == 2 })
    }
  }

  let illust: Work?

  init?(_ artwork: Artwork?, for reference: ShaftPlazaDraft.Reference?) {
    guard let artwork, let reference, let work = Work(artwork, for: reference) else { return nil }
    illust = work
  }

  private enum CodingKeys: CodingKey { case illust }

  init(from decoder: Decoder) throws {
    let fields = try? decoder.container(keyedBy: CodingKeys.self)
    illust = try? fields?.decodeIfPresent(Work.self, forKey: .illust)
  }
}

public struct ShaftPlazaReplyPreview: Decodable, Identifiable, Sendable {
  public let id: Int64
  public let uid: Int64
  public let displayName: String
  public let text: String
}
