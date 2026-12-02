import Foundation

public enum WidgetArtworkSource: String, Sendable {
  case recommendations, rankings

  public var feed: ArtworkFeed {
    switch self {
    case .recommendations: .recommendations
    case .rankings: .ranking(.daily, category: .illustration)
    }
  }

  public var browseURL: URL { URL(string: "pixshaft://browse/\(rawValue)")! }

  public init?(browseURL url: URL) {
    guard url.scheme?.lowercased() == "pixshaft", url.host?.lowercased() == "browse",
      url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
      url.pathComponents.count == 2 else { return nil }
    self.init(rawValue: url.lastPathComponent)
  }

  public func workURL(id: Int64) -> URL {
    guard id > 0 else { return browseURL }
    return URL(string: "pixshaft://artworks/\(id)")!
  }
}
