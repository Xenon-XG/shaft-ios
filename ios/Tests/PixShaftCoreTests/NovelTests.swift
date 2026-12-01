import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func novelSearchSeparatesURLIdentifiersFromKeywords() {
  #expect(Novel.id(from: " 42 ") == 42)
  #expect(Novel.id(from: "https://www.pixiv.net/en/novel/show.php?id=42") == 42)
  #expect(Novel.id(from: "https://www.pixiv.net/novel/show.php?id=1&id=42") == nil)
  #expect(Novel.id(from: "https://www.pixiv.net/artworks/42") == nil)
  #expect(Novel.id(from: "https://other.example/novel/show.php?id=42") == nil)
}

@Test func novelMarkupPreservesTextAroundLinksJumpsAndIllustrations() {
  let document = NovelDocument(
    text: """
      [chapter: 第一章]
      去[[jumpuri:Pixiv>https://www.pixiv.net/]]。[[rb:語>ご]][jump:2]往下读
      [newpage][uploadedimage:25]
      [pixivimage:42-3]
      [[jumpuri:标签>javascript:alert(1)]]
      """)
  #expect(
    document.blocks(pixivMarkup: true).map(\.content) == [
      .chapter("第一章"),
      .paragraph([
        .text("去"), .link("Pixiv", URL(string: "https://www.pixiv.net/")!),
        .text("。"), .ruby("語", "ご"),
      ]),
      .jump(2),
      .paragraph([.text("往下读")]),
      .pageBreak(2),
      .uploadedImage("25"),
      .artwork(42, page: 3),
      .paragraph([.text("标签")]),
    ])
  #expect(
    document.blocks(pixivMarkup: false).first?.content == .paragraph([.text("[chapter: 第一章]")]))
}

@Test func novelistCanReadAppWebViewTextWithoutExecutingJavaScript() async throws {
  let client = novelClient()
  let novel = try await client.novel(id: 42, access: novelAccess)
  let document = try await client.novelDocument(for: novel, access: novelAccess)
  #expect(novel.creator == "Author")
  #expect(novel.series?.id == 17)
  #expect(document.text == #"Text contains ",}" and });."#)
  #expect(document.imageURLs["25"]?.lastPathComponent == "picture.jpg")
  #expect(document.imageURLs["26"] == nil)
  #expect(document.previousID == 41)
  #expect(document.nextID == 43)
}

@Test func novelWebViewRejectsWrongDocumentID() {
  #expect(throws: PixivError.unexpectedResponse) {
    try NovelWebView.document(from: Data(webView.utf8), id: 43)
  }
}

@Test func visitorCanSearchAndReadAPublicNovelFixture() async throws {
  let client = novelClient()
  let first = try await client.novels(.search("本/猫"))
  let novel = try #require(first.items.first)
  #expect(first.items.map(\.id) == [42])
  #expect(first.next == .web(2))
  let second = try await client.novels(.search("本/猫"), cursor: first.next)
  #expect(second.items.isEmpty)
  #expect(second.next == nil)
  let document = try await client.novelDocument(for: novel)
  #expect(document.text == "Public text\n[newpage]\nContinues")
  #expect(document.nextID == 43)
}

@Test func novelSeriesPaginatesAndPrivateBookmarkRoutesKeepTheirScope() async throws {
  let client = novelClient()
  let novel = try await client.novel(id: 42, access: novelAccess)
  let series = try #require(novel.series)
  let batch = try await client.novels(.series(series), access: novelAccess)
  #expect(batch.items.map(\.id) == [42])
  let next = try #require(batch.next)
  let second = try await client.novels(.series(series), cursor: next, access: novelAccess)
  #expect(second.items.isEmpty)
  #expect(second.next == nil)
  await #expect(throws: PixivError.invalidURL) {
    try await client.novels(.ranking(.daily), cursor: next, access: novelAccess)
  }
  await #expect(throws: PixivError.authenticationRequired) {
    try await client.novels(.recommendations)
  }
  try await client.setNovelBookmark(true, novelID: 42, access: novelAccess)
  try await client.setNovelBookmark(false, novelID: 42, access: novelAccess)
}

private let novelAccess = PixivAccess(token: "fake-token", clientTime: "time", clientHash: "hash")
private let novelRow = """
  {"id":42,"title":"A novel","user":{"name":"Author"},"series":{"id":"17","title":"Series"},
   "visible":true,"x_restrict":0,"tags":[{"name":"flowers"},{}]}
  """
private let webView = #"""
  <script>Object.defineProperty(window, 'pixiv', {
    value: {"novel":{"id":"42","text":"Text contains \",}\" and });.",
      "images":{"25":{"novelImageId":"25","sl":2,"urls":{"original":"https://i.pximg.net/picture.jpg"}},
                "26":{"sl":6,"urls":{"original":"https://i.pximg.net/restricted.jpg"}}},
      "seriesNavigation":{"prevNovel":{"id":41},"nextNovel":{"id":"43"},},},},
    enumerable: true
  });</script>
  """#

private func novelClient() -> PixivClient {
  PixivClient { request in
    guard let url = request.url,
      let parts = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { throw URLError(.unsupportedURL) }
    func value(_ key: String) -> String? {
      parts.queryItems?.first(where: { $0.name == key })?.value
    }
    let authenticated = request.value(forHTTPHeaderField: "Authorization") == "Bearer fake-token"
    let text: String
    switch (parts.host, parts.percentEncodedPath) {
    case ("app-api.pixiv.net", "/v2/novel/detail") where authenticated && value("novel_id") == "42":
      text = "{\"novel\":\(novelRow)}"
    case ("app-api.pixiv.net", "/webview/v2/novel")
    where authenticated && value("id") == "42"
      && request.value(forHTTPHeaderField: "Accept") == "text/html":
      text = webView
    case ("app-api.pixiv.net", "/v2/novel/series")
    where authenticated && value("series_id") == "17":
      text =
        value("last_order") == "20"
        ? #"{"novels":[]}"#
        : """
        {"novels":[\(novelRow)],
         "next_url":"https://app-api.pixiv.net/v2/novel/series?series_id=17&last_order=20"}
        """
    case ("app-api.pixiv.net", "/v2/novel/bookmark/add") where authenticated:
      guard request.httpMethod == "POST",
        request.httpBody == Data("novel_id=42&restrict=private".utf8)
      else { throw URLError(.unsupportedURL) }
      text = "{}"
    case ("app-api.pixiv.net", "/v1/novel/bookmark/delete") where authenticated:
      guard request.httpMethod == "POST", request.httpBody == Data("novel_id=42".utf8)
      else { throw URLError(.unsupportedURL) }
      text = "{}"
    case ("www.pixiv.net", "/ajax/search/novels/%E6%9C%AC%2F%E7%8C%AB")
    where !authenticated && value("word") == "本/猫" && value("gs") == "0":
      text =
        value("p") == "2"
        ? #"{"error":false,"body":{"novel":{"data":[],"lastPage":2}}}"#
        : """
        {"error":false,"body":{"novel":{"data":[
          {"id":42,"title":"Public novel","xRestrict":0},
          {"id":"44","title":"Restricted","xRestrict":1}
        ],"lastPage":2}}}
        """
    case ("www.pixiv.net", "/ajax/novel/42") where !authenticated:
      text = #"""
        {"error":false,"body":{"id":"42","title":"Public novel","xRestrict":0,
        "content":"Public text\n[newpage]\nContinues","seriesNavData":{"nextNovel":{"id":43}}}}
        """#
    default:
      throw URLError(.unsupportedURL)
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(text.utf8), response)
  }
}
