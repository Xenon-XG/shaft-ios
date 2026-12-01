import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func imageMirrorsPreservePathAndNeverReceivePixivAccountHeaders() async throws {
  let source = try #require(URL(string: "https://i.pximg.net/img/x%20y.png?quality=90"))
  let route = try #require(PixivImageRoute(proxyURL: "https://mirror.example.test/pixiv/"))
  let destination = try route.destination(for: source)
  #expect(
    destination.absoluteString == "https://mirror.example.test/pixiv/img/x%20y.png?quality=90")
  let placeholder = try #require(URL(string: "https://s.pximg.net/common/images/placeholder.png"))
  #expect(try route.destination(for: placeholder) == placeholder)
  #expect(try PixivImageRoute.pixivRe.destination(for: source).host == "i.pixiv.re")
  #expect(PixivImageRoute(proxyURL: "http://mirror.example.test") == nil)
  #expect(PixivImageRoute(proxyURL: "https://name:password@mirror.example.test") == nil)
  #expect(PixivImageRoute(proxyURL: "https://mirror.example.test/?x=1") == nil)
  await #expect(throws: PixivError.invalidURL) {
    _ = try route.destination(for: destination)
  }
  let client = PixivClient { request in
    let url = try #require(request.url)
    #expect(url == destination)
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(request.value(forHTTPHeaderField: "X-Client-Hash") == nil)
    #expect(request.value(forHTTPHeaderField: "Referer") == "https://www.pixiv.net/")
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data([0x89]), response)
  }
  #expect(try await client.image(at: source, route: route) == Data([0x89]))
}
