import Foundation

public struct FanboxCreator: Decodable, Hashable, Identifiable, Sendable {
  struct Profile: Decodable, Hashable, Sendable {
    let name: String?
    let iconUrl: URL?
  }

  private let creatorId: String?
  private let user: Profile?
  public let description: String?
  private let coverImageUrl: URL?
  fileprivate let hasAdultContent: Bool?

  public var id: String { creatorId ?? "" }
  public var name: String { user?.name ?? id }
  public var cover: URL? { coverImageUrl?.publicServiceImage }
  public var avatar: URL? { user?.iconUrl?.publicServiceImage }
  public var url: URL? { Self.profileURL(id: id) }

  public static func identifier(from input: String) -> String? {
    let text = input.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if let url = URL(string: text), let host = url.host, url.isSecure(on: host) {
      if host == "www.fanbox.cc" || host == "fanbox.cc" {
        guard let component = url.pathComponents.dropFirst().first, component.hasPrefix("@")
        else { return nil }
        return validID(String(component.dropFirst()))
      }
      guard host.hasSuffix(".fanbox.cc") else { return nil }
      return validID(String(host.dropLast(".fanbox.cc".count)))
    }
    return validID(text.hasPrefix("@") ? String(text.dropFirst()) : text)
  }

  public static func profileURL(id: String) -> URL? {
    guard let id = validID(id) else { return nil }
    return PixivClient.url("www.fanbox.cc", path: "/@\(id)")
  }

  fileprivate static func validID(_ value: String) -> String? {
    value.range(of: #"^[a-z0-9_-]{1,64}$"#, options: .regularExpression) != nil ? value : nil
  }
}

public struct FanboxPost: Decodable, Identifiable, Sendable {
  private struct Cover: Decodable { let url: URL? }

  private let idValue: WireID
  public let title: String?
  public let excerpt: String?
  public let publishedDatetime: String?
  public let feeRequired: Int?
  public let isRestricted: Bool?
  public let likeCount: Int?
  public let commentCount: Int?
  private let creatorId: String?
  private let cover: Cover?
  private let coverImageUrl: URL?
  private let user: FanboxCreator.Profile?
  private let body: FanboxPostBody?
  fileprivate let hasAdultContent: Bool?
  private let tags: [String]?

  private enum CodingKeys: String, CodingKey {
    case idValue = "id"
    case title, excerpt, publishedDatetime, feeRequired, isRestricted, creatorId, cover,
      hasAdultContent, tags, likeCount, commentCount, coverImageUrl, body, user
  }

  public var id: Int64 { idValue.value }
  public var tagNames: [String] { tags ?? [] }
  public var image: URL? { cover?.url?.publicServiceImage ?? coverImageUrl?.publicServiceImage }
  public var creatorName: String? { user?.name }
  public var content: [FanboxContent] { isRestricted == false ? (body?.content ?? []) : [] }
  public var url: URL? {
    guard let creatorId, let validated = FanboxCreator.validID(creatorId), id > 0 else {
      return nil
    }
    return PixivClient.url("www.fanbox.cc", path: "/@\(validated)/posts/\(id)")
  }
}

public enum FanboxContent: Sendable {
  case text(AttributedString, heading: Bool)
  case image(preview: URL, original: URL)
  case link(title: String, url: URL)
}

private struct FanboxPostBody: Decodable, Sendable {
  struct Image: Decodable, Sendable {
    let thumbnailUrl: URL?
    let originalUrl: URL?

    var content: FanboxContent? {
      let thumbnail = thumbnailUrl?.publicServiceImage
      let original = originalUrl?.publicServiceImage
      guard let preview = thumbnail ?? original else { return nil }
      return .image(preview: preview, original: original ?? preview)
    }
  }

  struct File: Decodable, Sendable {
    let name: String?
    let url: URL?

    var content: FanboxContent? {
      guard let url, url.isSecure(on: "downloads.fanbox.cc") else { return nil }
      return .link(title: name ?? "附件", url: url)
    }
  }

  struct Embed: Decodable, Sendable {
    let serviceProvider: String?
    let contentId: String?

    var content: FanboxContent? {
      guard let serviceProvider, let contentId, !contentId.isEmpty else { return nil }
      let url: URL
      switch serviceProvider {
      case "youtube":
        url = PixivClient.url("www.youtube.com", path: "/watch", parameters: [("v", contentId)])
      case "vimeo":
        url = PixivClient.url("vimeo.com", path: "/\(contentId)")
      case "twitter":
        url = PixivClient.url("x.com", path: "/i/status/\(contentId)")
      case "fanbox":
        guard let profile = FanboxCreator.profileURL(id: contentId) else { return nil }
        url = profile
      default: return nil
      }
      return .link(title: serviceProvider, url: url)
    }
  }

  struct Link: Decodable, Sendable { let url: URL? }

  struct Block: Decodable, Sendable {
    struct Decoration: Decodable, Sendable {
      let offset: Int
      let length: Int
      let type: String?
      let url: URL?
    }

    let type: String?
    let text: String?
    let imageId: String?
    let fileId: String?
    let embedId: String?
    let urlEmbedId: String?
    let links: [Decoration]?
    let styles: [Decoration]?

    var formattedText: FanboxContent? {
      guard let text, !text.isEmpty else { return nil }
      var result = AttributedString(text)
      let length = text.utf16.count
      for item in (styles ?? []) + (links ?? []) {
        guard item.offset >= 0, item.offset <= length, item.length > 0,
          item.length <= length - item.offset,
          let range = Range(NSRange(location: item.offset, length: item.length), in: text),
          let start = AttributedString.Index(range.lowerBound, within: result),
          let end = AttributedString.Index(range.upperBound, within: result)
        else { continue }
        if let url = item.url, let host = url.host, url.isSecure(on: host) {
          result[start..<end].link = url
        }
        #if canImport(Darwin)
          if item.type == "bold" {
            result[start..<end].inlinePresentationIntent = .stronglyEmphasized
          }
        #endif
      }
      return .text(result, heading: type == "header")
    }
  }

  let text: String?
  let images: [Image]?
  let files: [File]?
  let blocks: [Block]?
  let imageMap: [String: Image]?
  let fileMap: [String: File]?
  let embedMap: [String: Embed]?
  let urlEmbedMap: [String: Link]?
  let video: Embed?

  var content: [FanboxContent] {
    if let blocks {
      return blocks.compactMap { block in
        switch block.type {
        case "p", "header": block.formattedText
        case "image": block.imageId.flatMap { imageMap?[$0]?.content }
        case "file": block.fileId.flatMap { fileMap?[$0]?.content }
        case "embed": block.embedId.flatMap { embedMap?[$0]?.content }
        case "url_embed": block.urlEmbedId.flatMap { id in
          guard let url = urlEmbedMap?[id]?.url, let host = url.host, url.isSecure(on: host)
          else { return nil }
          return .link(title: host, url: url)
        }
        default: nil
        }
      }
    }
    var result: [FanboxContent] = []
    if let text, !text.isEmpty { result.append(.text(AttributedString(text), heading: false)) }
    result.append(contentsOf: (images ?? []).compactMap(\.content))
    result.append(contentsOf: (files ?? []).compactMap(\.content))
    if let video = video?.content { result.append(video) }
    return result
  }
}

public struct FanboxComment: Decodable, Identifiable, Sendable {
  public let id: String
  public let body: String?
  public let createdDatetime: String?
  private let user: FanboxCreator.Profile?
  private let replies: [FanboxComment]?

  public var author: String? { user?.name }
  public var responses: [FanboxComment] { replies ?? [] }
}

public struct FanboxPlan: Decodable, Identifiable, Sendable {
  public let id: String
  public let title: String?
  public let description: String?
  public let fee: Int?
  fileprivate let hasAdultContent: Bool?
}

public struct FanboxAccess: Equatable, Sendable {
  fileprivate let cookieValue: String

  public init?(sessionCookieValue: String) {
    guard !sessionCookieValue.isEmpty, sessionCookieValue.utf8.allSatisfy({
      $0 == 0x21 || (0x23...0x2B).contains($0) || (0x2D...0x3A).contains($0)
        || (0x3C...0x5B).contains($0) || (0x5D...0x7E).contains($0)
    }) else { return nil }
    cookieValue = sessionCookieValue
  }
}

public struct ComicBanner: Decodable, Identifiable, Sendable {
  public let id: Int64
  private let image_url: URL?
  private let url: URL?

  public var image: URL? { image_url?.publicServiceImage }
  public var link: URL? { url?.isSecure(on: "comic.pixiv.net") == true ? url : nil }
}

public struct ComicWork: Decodable, Identifiable, Sendable {
  public let id: Int64
  public let title: String?
  public let author: String?
  private let main_image_url: URL?
  private let thumbnail_image_url: URL?
  public let stories_count: Int?

  public var image: URL? {
    main_image_url?.publicServiceImage ?? thumbnail_image_url?.publicServiceImage
  }

  public var url: URL {
    PixivClient.url("comic.pixiv.net", path: "/works/\(id)")
  }
}

public struct ComicCatalog: Sendable {
  public let banners: [ComicBanner]
  public let works: [ComicWork]
}

private struct FanboxMessage<Body: Decodable>: Decodable { let body: Body }
private struct FanboxRecommendation: Decodable { let creators: [FanboxCreator] }
private struct FanboxPosts: Decodable { let posts: [FanboxPost] }
private struct FanboxFollowingPage: Decodable {
  let items: [FanboxPost]
  let nextUrl: URL?
}
private struct FanboxPlans: Decodable { let plans: [FanboxPlan] }
private struct FanboxPostPayload: Decodable { let post: FanboxPost }
private struct FanboxCommentPage: Decodable {
  struct List: Decodable { let items: [FanboxComment]? }
  let commentList: List?
}
private struct AppComicTop: Decodable {
  struct Payload: Decodable {
    let banners: [ComicBanner]?
    let recent_updated_official_works: [ComicWork]?
  }
  let data: Payload
}

extension URL {
  fileprivate var publicServiceImage: URL? {
    if let pixivDisplayImage { return pixivDisplayImage }
    guard let host, isSecure(on: host) else { return nil }
    if ["pixiv.pximg.net", "downloads.fanbox.cc"].contains(host)
      || host == "comic.pixiv.net" || host.hasSuffix(".comic.pixiv.net")
    {
      return self
    }
    return nil
  }
}

extension PixivClient {
  public func fanboxRecommendations() async throws -> [FanboxCreator] {
    let list: FanboxRecommendation = try await fanbox(
      "/creator.listRecommended", parameters: [("limit", "20")])
    return list.creators.filter { $0.hasAdultContent == false && $0.url != nil }
  }

  public func fanboxPosts(creatorID: String) async throws -> [FanboxPost] {
    guard FanboxCreator.validID(creatorID) != nil else { throw PixivError.invalidURL }
    let list: FanboxPosts = try await fanbox(
      "/post.listCreator", parameters: [("creatorId", creatorID), ("limit", "20")])
    return list.posts.filter { $0.hasAdultContent == false && $0.url != nil }
  }

  public func fanboxFollowing(access: FanboxAccess, cursor: PageCursor? = nil) async throws
    -> FeedBatch<FanboxPost>
  {
    let path = "/post.listHome"
    let url: URL
    switch cursor {
    case nil:
      url = Self.url("api.fanbox.cc", path: path, parameters: [("limit", "10")])
    case .app(let next) where next.isSecure(on: "api.fanbox.cc") && next.path == path
      && next.fragment == nil:
      url = next
    default:
      throw PixivError.invalidURL
    }
    let page: FanboxFollowingPage = try await fanbox(url, access: access)
    let next = page.nextUrl.flatMap { cursor -> PageCursor? in
      guard cursor != url, cursor.isSecure(on: "api.fanbox.cc"), cursor.path == path,
        cursor.fragment == nil
      else { return nil }
      return .app(cursor)
    }
    return FeedBatch(
      items: page.items.filter { $0.hasAdultContent == false && $0.url != nil }, next: next)
  }

  public func fanboxPost(id: Int64, access: FanboxAccess? = nil) async throws -> FanboxPost {
    guard id > 0 else { throw PixivError.invalidURL }
    let parameters = [("postId", String(id))]
    let result: FanboxPostPayload
    do {
      result = try await fanbox("/post.info", parameters: parameters, access: access)
    } catch PixivError.forbidden {
      result = try await fanbox("/post.get", parameters: parameters, access: access)
    }
    guard result.post.id == id, result.post.hasAdultContent == false, result.post.url != nil else {
      throw PixivError.unavailable
    }
    return result.post
  }

  public func fanboxComments(for post: FanboxPost, access: FanboxAccess? = nil) async throws
    -> [FanboxComment]
  {
    guard post.hasAdultContent == false, post.isRestricted == false else { return [] }
    let result: FanboxCommentPage = try await fanbox(
      "/post.getComments", parameters: [("postId", String(post.id)), ("limit", "20")], access: access)
    return result.commentList?.items ?? []
  }

  public func fanboxPlans(creatorID: String) async throws -> [FanboxPlan] {
    guard FanboxCreator.validID(creatorID) != nil else { throw PixivError.invalidURL }
    let list: FanboxPlans = try await fanbox(
      "/plan.listCreator", parameters: [("creatorId", creatorID)])
    return list.plans.filter { $0.hasAdultContent == false }
  }

  public func comicCatalog(access: PixivAccess) async throws -> ComicCatalog {
    let url = Self.url("comic.pixiv.net", path: "/api/app/top/v8")
    let page: AppComicTop = try await decode(fetch(request(url, access: access)))
    return ComicCatalog(
      banners: (page.data.banners ?? []).filter { $0.id > 0 && $0.link != nil && $0.image != nil },
      works: (page.data.recent_updated_official_works ?? []).filter { $0.id > 0 })
  }

  private func fanbox<Body: Decodable>(
    _ path: String, parameters: [(String, String)], access: FanboxAccess? = nil
  ) async throws -> Body {
    let url = Self.url("api.fanbox.cc", path: path, parameters: parameters)
    return try await fanbox(url, access: access)
  }

  private func fanbox<Body: Decodable>(_ url: URL, access: FanboxAccess?) async throws -> Body {
    guard url.isSecure(on: "api.fanbox.cc") else { throw PixivError.invalidURL }
    var request = request(url)
    request.setValue("https://www.fanbox.cc", forHTTPHeaderField: "Origin")
    request.setValue("https://www.fanbox.cc/", forHTTPHeaderField: "Referer")
    if let access {
      request.cachePolicy = .reloadIgnoringLocalCacheData
      request.setValue("FANBOXSESSID=\(access.cookieValue)", forHTTPHeaderField: "Cookie")
    }
    do {
      let result: FanboxMessage<Body> = try await decode(fetch(request))
      return result.body
    } catch PixivError.authenticationRequired where access != nil {
      throw FanboxRequestError.sessionExpired
    } catch PixivError.http(let status) {
      throw FanboxRequestError.http(status)
    }
  }
}

private enum FanboxRequestError: LocalizedError {
  case sessionExpired
  case http(Int)

  var errorDescription: String? {
    switch self {
    case .sessionExpired: "FANBOX 会话已失效，请重新登录。"
    case .http(let status): "FANBOX 请求失败（HTTP \(status)）。"
    }
  }
}
