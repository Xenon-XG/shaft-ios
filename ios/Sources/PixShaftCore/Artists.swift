import Foundation

public enum WorkVisibility: String, Codable, CaseIterable, Sendable {
  case all
  case publicOnly = "public"
  case privateOnly = "private"
}

public struct Artist: Hashable, Identifiable, Sendable {
  public let id: Int64
  public let name: String
  public let handle: String?
  public let avatar: URL?
  public let isFollowed: Bool?
  public internal(set) var workPreviews: [ArtistWorkPreview] = []

  public static func id(fromLink text: String) -> Int64? {
    guard let url = URL(string: text),
      url.isSecure(on: "www.pixiv.net") || url.isSecure(on: "pixiv.net"),
      url.pathComponents.dropLast().last == "users",
      let id = Int64(url.lastPathComponent), id > 0
    else { return nil }
    return id
  }

  public static func pixivURL(id: Int64) -> URL {
    PixivClient.url("www.pixiv.net", path: "/users/\(id)")
  }
}

public struct ArtistProfile: Sendable {
  public let artist: Artist
  public let biography: String
  public let illustrations: Int?
  public let manga: Int?
  public let novels: Int?
}

public enum ArtistFeed: Hashable, Sendable {
  case search(String)
  case following(Int64, WorkVisibility)
  case followers(Int64)
  case recommended
  case related(Int64)
}

public enum ArtistWorkPreview: Hashable, Sendable {
  case artwork(Artwork)
  case novel(Novel)
}

struct AppArtist: Decodable {
  let id: WireID?
  let name: String?
  let account: String?
  let profile_image_urls: AppArtwork.Images?
  let is_followed: Bool?
  let comment: String?

  var artist: Artist? {
    guard let id = id?.value, id > 0, let name, !name.isEmpty else { return nil }
    return Artist(
      id: id, name: name, handle: account, avatar: profile_image_urls?.display,
      isFollowed: is_followed)
  }
}

struct AppArtistProfile: Decodable {
  struct Counts: Decodable {
    let total_illusts: Int?
    let total_manga: Int?
    let total_novels: Int?
  }

  let user: AppArtist
  let profile: Counts?
}

struct AppArtistPage: Decodable {
  struct Preview: Decodable {
    let user: AppArtist?
    let is_muted: Bool?
    let illusts: [AppArtwork]?
    let novels: [AppNovel]?

    var artist: Artist? {
      guard is_muted != true, var artist = user?.artist else { return nil }
      let illustrations = (illusts ?? []).compactMap(\.artwork)
      let novels = (novels ?? []).compactMap(\.novel).filter { $0.cover != nil }
      artist.workPreviews = illustrations.map(ArtistWorkPreview.artwork) + novels.map(ArtistWorkPreview.novel)
      return artist
    }
  }

  let user_previews: [Preview]
  let next_url: URL?
}

struct WebArtistProfile: Decodable {
  let userId: WireID?
  let name: String?
  let imageBig: URL?
  let image: URL?
  let comment: String?
}

extension PixivClient {
  public func artist(id: Int64, access: PixivAccess? = nil) async throws -> ArtistProfile {
    guard id > 0 else { throw PixivError.invalidURL }
    guard let access else {
      let web: WebArtistProfile = try await webBody(
        "/ajax/user/\(id)", parameters: [("full", "1"), ("lang", "zh")])
      guard web.userId?.value == id, let name = web.name, !name.isEmpty else {
        throw PixivError.unavailable
      }
      return ArtistProfile(
        artist: Artist(
          id: id, name: name, handle: nil,
          avatar: web.imageBig?.pixivImage ?? web.image?.pixivImage,
          isFollowed: nil),
        biography: web.comment ?? "", illustrations: nil, manga: nil, novels: nil)
    }
    let url = Self.url(
      Self.appHost, path: "/v2/user/detail",
      parameters: [("filter", "for_ios"), ("user_id", String(id))])
    let info: AppArtistProfile = try await decode(fetch(request(url, access: access)))
    guard let artist = info.user.artist, artist.id == id else { throw PixivError.unavailable }
    return ArtistProfile(
      artist: artist, biography: info.user.comment ?? "",
      illustrations: info.profile?.total_illusts,
      manga: info.profile?.total_manga, novels: info.profile?.total_novels)
  }

  public func artists(
    _ feed: ArtistFeed, cursor: PageCursor? = nil, access: PixivAccess? = nil
  ) async throws -> FeedBatch<Artist> {
    guard let access else { throw PixivError.authenticationRequired }
    let (path, parameters): (String, [(String, String)])
    switch feed {
    case .search(let word):
      path = "/v1/search/user"
      parameters = [("filter", "for_ios"), ("word", word)]
    case .following(let id, let visibility):
      path = "/v1/user/following"
      parameters = [
        ("filter", "for_android"), ("user_id", String(id)), ("restrict", visibility.rawValue),
      ]
    case .followers(let id):
      path = "/v1/user/follower"
      parameters = [("filter", "for_ios"), ("user_id", String(id))]
    case .recommended:
      path = "/v1/user/recommended"
      parameters = [("filter", "for_ios")]
    case .related(let id):
      guard id > 0 else { throw PixivError.invalidURL }
      path = "/v1/user/related"
      parameters = [("filter", "for_android"), ("seed_user_id", String(id))]
    }
    let url = try appPageURL(path: path, parameters: parameters, cursor: cursor)
    let result: AppArtistPage = try await decode(fetch(request(url, access: access)))
    let artists = result.user_previews.compactMap(\.artist)
    return FeedBatch(items: artists, next: nextAppPage(result.next_url, after: url))
  }

  public func setArtistFollowed(
    _ enabled: Bool, id: Int64, isPrivate: Bool, access: PixivAccess
  ) async throws {
    guard id > 0 else { throw PixivError.invalidURL }
    let path = enabled ? "/v1/user/follow/add" : "/v1/user/follow/delete"
    var request = request(Self.url(Self.appHost, path: path), access: access)
    var form = [("user_id", String(id))]
    if enabled { form.append(("restrict", isPrivate ? "private" : "public")) }
    Self.setForm(form, on: &request)
    _ = try await fetch(request)
  }
}
