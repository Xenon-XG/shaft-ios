import Foundation

public enum PixivWorkLink: Hashable, Identifiable, Sendable {
  case artwork(Int64)
  case novel(Int64)
  case artist(Int64)

  public var id: Self { self }

  public init?(url: URL) {
    if ["pixiv", "pixshaft"].contains(url.scheme?.lowercased() ?? "") {
      guard url.user == nil, url.password == nil, url.port == nil,
        let identifier = Int64(url.lastPathComponent), identifier > 0,
        url.pathComponents.count == 2
      else { return nil }
      switch url.host?.lowercased() {
      case "illusts", "artworks": self = .artwork(identifier)
      case "novels": self = .novel(identifier)
      case "users": self = .artist(identifier)
      default: return nil
      }
    } else {
      guard url.isSecure(on: "www.pixiv.net") || url.isSecure(on: "pixiv.net") else { return nil }
      if let artist = Artist.id(fromLink: url.absoluteString) {
        self = .artist(artist)
      } else if let work = Artwork.id(from: url.absoluteString) {
        self = .artwork(work)
      } else if let novel = Novel.id(from: url.absoluteString) {
        self = .novel(novel)
      } else {
        return nil
      }
    }
  }
}

public struct NoticeFeed: Hashable, Sendable {
  public let groupID: Int64?

  public init(groupID: Int64? = nil) { self.groupID = groupID }
}

public struct PixivNotice: Identifiable, Sendable {
  public let id: Int64
  public let text: String
  public let date: String?
  public let isRead: Bool
  public let groupTitle: String?
  public let groupHasUnread: Bool
  public let link: PixivWorkLink?
  public let website: URL?
  public let icon: URL?
  public let thumbnail: URL?
}

public struct AnnouncementCategory: Identifiable, Sendable {
  public let id: Int
  public let title: String
  public let announcements: [PixivAnnouncement]
}

public struct PixivAnnouncement: Identifiable, Sendable {
  public let id: Int64
  public let title: String
  public let date: String?
  public let website: URL
}

extension PixivClient {
  public func notifications(
    _ feed: NoticeFeed, cursor: PageCursor? = nil, access: PixivAccess? = nil
  ) async throws -> FeedBatch<PixivNotice> {
    guard let access else { throw PixivError.authenticationRequired }
    let path: String
    var parameters: [(String, String)] = []
    if let id = feed.groupID {
      guard id > 0 else { throw PixivError.invalidURL }
      path = "/v1/notification/view-more"
      parameters.append(("notification_id", String(id)))
    } else {
      path = "/v1/notification/list"
    }
    let url = try appPageURL(path: path, parameters: parameters, cursor: cursor)
    let result: AppNoticePage = try await decode(fetch(request(url, access: access)))
    return FeedBatch(
      items: (result.notifications ?? []).compactMap(\.notice),
      next: nextAppPage(result.next_url, after: url))
  }

  public func announcementCategories(access: PixivAccess) async throws -> [AnnouncementCategory] {
    let url = Self.url(Self.appHost, path: "/v1/info/latest", parameters: [])
    let result: AppInfoPage = try await decode(fetch(request(url, access: access)))
    return (result.categorized_infos ?? []).compactMap(\.category)
  }

  public func announcements(
    _ id: Int, cursor: PageCursor? = nil, access: PixivAccess? = nil
  ) async throws -> FeedBatch<PixivAnnouncement> {
    guard let access else { throw PixivError.authenticationRequired }
    guard id > 0 else { throw PixivError.invalidURL }
    let url = try appPageURL(
      path: "/v1/info/list", parameters: [("cid", String(id))], cursor: cursor)
    let result: AppInfoPage = try await decode(fetch(request(url, access: access)))
    return FeedBatch(
      items: result.categorized_info?.category?.announcements ?? [],
      next: nextAppPage(result.next_url, after: url))
  }
}

private struct AppNoticePage: Decodable {
  struct Entry: Decodable {
    struct Content: Decodable {
      let text: String?
      let left_image: URL?
      let right_image: URL?
    }

    struct More: Decodable {
      let title: String?
      let unread_exists: Bool?
    }

    let id: Int64
    let created_datetime: String?
    let content: Content?
    let view_more: More?
    let target_url: URL?
    let is_read: Bool?

    var notice: PixivNotice? {
      guard id > 0, let content, let text = content.text, !text.isEmpty else { return nil }
      return PixivNotice(
        id: id, text: text, date: created_datetime, isRead: is_read ?? true,
        groupTitle: view_more.map { $0.title ?? "更多通知" },
        groupHasUnread: view_more?.unread_exists ?? false,
        link: target_url.flatMap(PixivWorkLink.init(url:)),
        website: target_url?.openableHTTPS,
        icon: content.left_image?.pixivDisplayImage,
        thumbnail: content.right_image?.pixivDisplayImage)
    }
  }

  let notifications: [Entry]?
  let next_url: URL?
}

private struct AppInfoPage: Decodable {
  struct Entry: Decodable {
    let id: Int64
    let title: String?
    let date: String?
    let url: URL?

    var announcement: PixivAnnouncement? {
      guard id > 0, let title, !title.isEmpty, let website = url?.openableHTTPS else { return nil }
      return PixivAnnouncement(id: id, title: title, date: date, website: website)
    }
  }

  struct Category: Decodable {
    let category_id: Int
    let category_title: String?
    let info_list: [Entry]?

    var category: AnnouncementCategory? {
      guard category_id > 0 else { return nil }
      return AnnouncementCategory(
        id: category_id, title: category_title ?? "公告",
        announcements: (info_list ?? []).compactMap(\.announcement))
    }
  }

  let categorized_infos: [Category]?
  let categorized_info: Category?
  let next_url: URL?
}

extension URL {
  fileprivate var openableHTTPS: URL? {
    guard scheme?.lowercased() == "https", let host, isSecure(on: host.lowercased())
    else { return nil }
    return self
  }
}
