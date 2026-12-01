import Foundation

public struct PixivImageRoute: Hashable, Sendable {
  private let baseURL: URL?

  public static let official = Self(baseURL: nil)
  public static let pixivCat = Self(baseURL: URL(string: "https://i.pixiv.cat"))
  public static let pixivRe = Self(baseURL: URL(string: "https://i.pixiv.re"))
  public static let pixivNL = Self(baseURL: URL(string: "https://i.pixiv.nl"))

  private init(baseURL: URL?) { self.baseURL = baseURL }

  public init?(proxyURL: String) {
    let input = proxyURL.trimmingCharacters(in: .whitespacesAndNewlines)
    guard var components = URLComponents(string: input),
      components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty,
      components.user == nil, components.password == nil,
      components.query == nil, components.fragment == nil,
      (1...65_535).contains(components.port ?? 443)
    else { return nil }
    components.scheme = "https"
    guard let base = components.url else { return nil }
    self.init(baseURL: base)
  }

  public var host: String { baseURL?.host ?? "i.pximg.net" }

  public func destination(for source: URL) throws -> URL {
    guard source.pixivDisplayImage != nil else { throw PixivError.invalidURL }
    guard let baseURL, source.host?.lowercased() == "i.pximg.net",
      let original = URLComponents(url: source, resolvingAgainstBaseURL: false),
      var target = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)
    else { return source }
    while target.percentEncodedPath.hasSuffix("/") { target.percentEncodedPath.removeLast() }
    target.percentEncodedPath += original.percentEncodedPath
    target.percentEncodedQuery = original.percentEncodedQuery
    guard let url = target.url else { throw PixivError.invalidURL }
    return url
  }
}
