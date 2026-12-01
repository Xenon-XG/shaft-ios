import Foundation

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
