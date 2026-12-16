import Foundation

/// A typed/posted search value never becomes an arbitrary browser navigation.
public enum PixivSearchInput: Equatable, Sendable {
  case empty
  case query(String)
  case id(Int64)
  case work(PixivWorkLink)
  case invalidLink

  public init(_ input: String) {
    let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
    if value.isEmpty { self = .empty; return }
    func asciiDigits(_ text: some StringProtocol) -> Bool {
      !text.isEmpty && text.utf8.allSatisfy { (48...57).contains($0) }
    }
    if asciiDigits(value) {
      if let id = Int64(value), id > 0 { self = .id(id) }
      else { self = .invalidLink }
      return
    }
    let links = value.split(whereSeparator: \.isWhitespace).filter { token in
      let name = token.lowercased()
      return token.contains("://") || name.hasPrefix("https:") || name.hasPrefix("http:")
        || name.hasPrefix("www.") || name.hasPrefix("pixiv.net") || name.hasPrefix("//")
    }
    guard !links.isEmpty else { self = .query(value); return }
    guard links.count == 1, let token = links.first else { self = .invalidLink; return }
    let lc = token.lowercased()
    let raw = (lc.hasPrefix("www.pixiv.net/") || lc.hasPrefix("pixiv.net/"))
      ? "https://" + String(token) : String(token)
    guard let parts = URLComponents(string: raw),
      parts.scheme?.lowercased() == "https", parts.user == nil,
      parts.password == nil, parts.port == nil,
      ["www.pixiv.net", "pixiv.net"].contains(parts.host?.lowercased() ?? ""),
      let rawPath = parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).first,
      rawPath.isEmpty
    else { self = .invalidLink; return }

    var path = Array(parts.percentEncodedPath.split(separator: "/", omittingEmptySubsequences: false).dropFirst())
    if path.last?.isEmpty == true { path.removeLast() }
    if let first = path.first, ["en", "ja", "ko", "zh", "zh-cn", "zh-tw"].contains(first.lowercased()) {
      path.removeFirst()
    }
    func positiveID(_ value: some StringProtocol) -> Int64? {
      guard asciiDigits(value), let id = Int64(value), id > 0 else { return nil }
      return id
    }

    if path.count == 2, let id = positiveID(path[1]) {
      switch path[0] {
      case "artworks", "i": self = .work(.artwork(id))
      case "users", "u": self = .work(.artist(id))
      case "n": self = .work(.novel(id))
      default: self = .invalidLink
      }
      return
    }
    let items = parts.queryItems ?? []
    func queryID(_ key: String) -> Int64? {
      let ids = items.filter { $0.name == key }
      guard ids.count == 1, let id = ids[0].value else { return nil }
      return positiveID(id)
    }
    switch path {
    case ["novel", "show.php"]:
      self = queryID("id").map { .work(.novel($0)) } ?? .invalidLink
    case ["member_illust.php"]:
      self = queryID("illust_id").map { .work(.artwork($0)) } ?? .invalidLink
    case ["member.php"]:
      self = queryID("id").map { .work(.artist($0)) } ?? .invalidLink
    default:
      self = .invalidLink
    }
  }
}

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
