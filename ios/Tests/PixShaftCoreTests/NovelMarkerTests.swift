import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func pixivNovelMarkersListAndSaveOneBasedPages() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fake-token")
    let result: String
    switch url.path {
    case "/v2/novel/markers":
      result = #"""
        {"marked_novels":[
          {"novel":{"id":5,"title":"Novel","x_restrict":0},"novel_marker":{"page":3}},
          {"novel":{"id":6,"title":"Invalid","x_restrict":0},"novel_marker":{"page":0}}],
        "next_url":"https://app-api.pixiv.net/v2/novel/markers?offset=30"}
        """#
    case "/v1/novel/marker/add":
      #expect(request.httpMethod == "POST")
      #expect(
        String(decoding: try #require(request.httpBody), as: UTF8.self) == "novel_id=5&page=3")
      result = "{}"
    case "/v1/novel/marker/delete":
      #expect(String(decoding: try #require(request.httpBody), as: UTF8.self) == "novel_id=5")
      result = "{}"
    default: throw URLError(.unsupportedURL)
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(result.utf8), response)
  }
  let access = PixivAccess(token: "fake-token", clientTime: "time", clientHash: "hash")
  let page = try await client.novelMarkers(access: access)
  #expect(page.items.map(\.id) == [5])
  #expect(page.items.first?.page == 3)
  #expect(page.next != nil)
  try await client.setNovelMarker(page: 3, novelID: 5, access: access)
  try await client.setNovelMarker(page: nil, novelID: 5, access: access)
  await #expect(throws: PixivError.invalidURL) {
    try await client.setNovelMarker(page: 0, novelID: 5, access: access)
  }
}

@Test func novelWebViewRecognizesTheServerMarkerWithoutExecutingThePage() throws {
  let html = #"""
    <script>Object.defineProperty(window, 'pixiv', {value:
    {"novel":{"id":5,"text":"One[newpage]Two","marker":{"page":2}}}
    });</script>
    """#
  let document = try NovelWebView.document(from: Data(html.utf8), id: 5)
  #expect(document.markerPage == 2)
  #expect(document.blocks(pixivMarkup: true).contains { $0.content == .pageBreak(2) })
}
