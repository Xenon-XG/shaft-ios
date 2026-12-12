import Foundation
import Testing

@testable import PixShaftCore

@Test func novelSearchMatchesVisibleWordsAcrossMarkupAndIgnoresHiddenDestinations() throws {
  let blocks = NovelDocument(text: """
    [chapter:Sky]
    🌻藍[[rb:空>そら]] [[jumpuri:SkY>https://example.test/sky]] sky
    [newpage][jump:1][uploadedimage:88][pixivimage:44-3]
    """).blocks(pixivMarkup: true)
  let matches = try NovelTextSearch(query: "sky").find(in: blocks)
  #expect(matches.hits.map(\.excerpt) == ["Sky", "SkY", "sky"])
  #expect(matches.hits.map(\.blockID) == [0, 1, 1])
  #expect(matches.byBlock[1]?.count == 2)
  #expect(matches.firstIndex(startingAt: 1) == 1)
  #expect(matches.firstIndex(startingAt: 2) == 0)
  let literal = try NovelTextSearch(query: "sky", caseSensitive: true).find(in: blocks)
  #expect(literal.hits.map(\.excerpt) == ["sky"])
  let ruby = try NovelTextSearch(query: "藍空（そら） SkY").find(in: blocks)
  let hit = try #require(ruby.hits.first)
  #expect(hit.leading == "🌻")
  #expect(hit.trailing == " sky")
  let rendered = AttributedString("🌻藍空（そら） SkY sky")
  let range = try #require(Range<AttributedString.Index>(hit.range, in: rendered))
  #expect(String(rendered[range].characters) == hit.excerpt)
}

@Test func novelSearchSupportsRegexHandlesInvalidPatternsAndLimitsTheResults() throws {
  let blocks = NovelDocument(text: "a.a 🧑🏽‍🎨 12 32").blocks(pixivMarkup: false)
  #expect(try NovelTextSearch(query: ".").find(in: blocks).hits.count == 1)
  #expect(try NovelTextSearch(query: "").find(in: blocks).hits.isEmpty)
  #expect(try NovelTextSearch(query: "^", regularExpression: true).find(in: blocks).hits.isEmpty)
  let numbers = try NovelTextSearch(query: #"[0-9]+"#, regularExpression: true).find(in: blocks)
  #expect(numbers.hits.map(\.excerpt) == ["12", "32"])
  #expect(throws: NovelTextSearch.Failure.invalidPattern) {
    try NovelTextSearch(query: "(", regularExpression: true).find(in: blocks)
  }
  let dense = NovelDocument(text: String(repeating: "雪", count: 2_001)).blocks(pixivMarkup: false)
  let capped = try NovelTextSearch(query: "雪").find(in: dense)
  #expect(capped.hits.count == 2_000)
  #expect(capped.truncated)
  #expect(capped.hits.last?.trailing == "雪")
}

@Test func novelMarkdownPreservesLinksHeadingsAndImageReferencesWithoutRenderingRawHTML() throws {
  let blocks = NovelDocument(text: """
    [chapter:海*章]
    [[rb:星>ほし]] [[jumpuri:阅读>https://example.test/a(b)]]
    [newpage][jump:1][uploadedimage:77][uploadedimage:88][pixivimage:42-2]
    <script>test</script>
    """).blocks(pixivMarkup: true)
  let url = try #require(URL(string: "https://i.pximg.net/img-original/cover.jpg"))
  let data = try NovelMarkdown.encode(title: "海边", creator: "作者", pixivID: 123, blocks: blocks, imageURLs: ["77": url])
  let text = String(decoding: data, as: UTF8.self)
  #expect(text.hasPrefix("# 海边\n"))
  #expect(text.contains("https://www.pixiv.net/novel/show.php?id=123"))
  #expect(text.contains("## 海\\*章"))
  #expect(text.contains("星（ほし） [阅读](<https://example.test/a(b)>)"))
  #expect(text.contains("![小说插图 77](<https://i.pximg.net/img-original/cover.jpg>)"))
  #expect(text.contains("（插图暂不可用）"))
  #expect(text.contains("[Pixiv 插图 42 · 第 2 张](https://www.pixiv.net/artworks/42)"))
  #expect(!text.contains("<script>"))
}
