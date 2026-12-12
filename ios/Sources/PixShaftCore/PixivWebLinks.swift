import Foundation

extension PixivWorkLink {
  /// A share sheet can include a title and hashtags alongside the link.
  public init?(searchInput: String) {
    let links = searchInput.split(whereSeparator: \.isWhitespace).filter { $0.contains("://") }
    guard links.count == 1, let url = URL(string: String(links[0])) else { return nil }
    if let target = Self(url: url) {
      self = target
      return
    }

    if url.isSecure(on: "i.pximg.net") {
      let parts = url.deletingPathExtension().lastPathComponent.split(separator: "_")
      guard parts.count >= 2, let id = Self.positiveID(parts[0]) else { return nil }
      let page = parts[1]
      if page.hasPrefix("ugoira") {
        let dimensions = page.dropFirst(6).split(separator: "x", omittingEmptySubsequences: false)
        guard dimensions.count <= 2, dimensions.allSatisfy(Self.isNumber) else { return nil }
      } else {
        guard page.hasPrefix("p"), Self.isNumber(page.dropFirst()) else { return nil }
      }
      self = .artwork(id)
      return
    }

    guard url.isSecure(on: "www.pixiv.net") || url.isSecure(on: "pixiv.net") else { return nil }
    let path = url.pathComponents.dropFirst()
    if path.count == 2, let kind = path.first, let id = Self.positiveID(url.lastPathComponent) {
      switch kind {
      case "i": self = .artwork(id)
      case "u": self = .artist(id)
      case "n": self = .novel(id)
      default: return nil
      }
      return
    }

    guard path.count == 1, let page = path.first,
      let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
    else { return nil }
    let key = page == "member_illust.php" ? "illust_id" : "id"
    let matches = items.filter { $0.name == key }
    guard matches.count == 1, let raw = matches[0].value, let id = Self.positiveID(raw)
    else { return nil }
    switch page {
    case "member_illust.php": self = .artwork(id)
    case "member.php": self = .artist(id)
    default: return nil
    }
  }

  private static func positiveID(_ value: some StringProtocol) -> Int64? {
    guard isNumber(value), let id = Int64(value), id > 0
    else { return nil }
    return id
  }

  private static func isNumber(_ value: some StringProtocol) -> Bool {
    !value.isEmpty && value.allSatisfy { $0.isASCII && $0.isNumber }
  }
}

extension ArtworkFeed {
  public var pixivWebURL: URL? {
    switch self {
    case .ranking(let mode, let category, let date):
      var parameters = [("mode", mode.appMode), ("content", category.rawValue)]
      if let date { parameters.append(("date", date.replacingOccurrences(of: "-", with: ""))) }
      return PixivClient.url("www.pixiv.net", path: "/ranking.php", parameters: parameters)
    case .search(let word, let category, let options):
      let route = options.media == .manga || category == .manga ? "manga" : "artworks"
      return PixivClient.url(
        "www.pixiv.net", path: "/tags/\(PixivClient.encode(options.taggedWord(word)))/\(route)")
    default:
      return nil
    }
  }
}

extension NovelFeed {
  public var pixivWebURL: URL? {
    switch self {
    case .search(let word, let options):
      PixivClient.url(
        "www.pixiv.net", path: "/tags/\(PixivClient.encode(options.taggedWord(word)))/novels")
    default:
      nil
    }
  }
}
