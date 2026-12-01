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
  private let creatorId: String?
  private let cover: Cover?
  fileprivate let hasAdultContent: Bool?
  private let tags: [String]?

  private enum CodingKeys: String, CodingKey {
    case idValue = "id"
    case title, excerpt, publishedDatetime, feeRequired, isRestricted, creatorId, cover,
      hasAdultContent, tags
  }

  public var id: Int64 { idValue.value }
  public var tagNames: [String] { tags ?? [] }
  public var image: URL? { cover?.url?.publicServiceImage }
  public var url: URL? {
    guard let creatorId, let validated = FanboxCreator.validID(creatorId), id > 0 else {
      return nil
    }
    return PixivClient.url("www.fanbox.cc", path: "/@\(validated)/posts/\(id)")
  }
}

public struct FanboxPlan: Decodable, Identifiable, Sendable {
  public let id: String
  public let title: String?
  public let description: String?
  public let fee: Int?
  fileprivate let hasAdultContent: Bool?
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
private struct FanboxPlans: Decodable { let plans: [FanboxPlan] }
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

  private func fanbox<Body: Decodable>(_ path: String, parameters: [(String, String)]) async throws
    -> Body
  {
    let url = Self.url("api.fanbox.cc", path: path, parameters: parameters)
    var request = request(url)
    request.setValue("https://www.fanbox.cc", forHTTPHeaderField: "Origin")
    request.setValue("https://www.fanbox.cc/", forHTTPHeaderField: "Referer")
    let result: FanboxMessage<Body> = try await decode(fetch(request))
    return result.body
  }
}
