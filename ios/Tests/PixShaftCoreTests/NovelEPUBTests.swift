import Foundation
import Testing
import ZIPFoundation

@testable import PixShaftCore

#if canImport(FoundationXML)
  import FoundationXML
#endif

@Test func novelEPUBCreatesAReadablePackageWithChapterAnchorsAndEmbeddedImages() throws {
  let document = NovelDocument(text: """
    [chapter:A & B]
    [[rb:星>ほし]] [[jumpuri:site>https://example.test/?a=1&b=2]] & text
    [uploadedimage:10][uploadedimage:10]
    [newpage][jump:1][pixivimage:12-2][uploadedimage:11]
    """)
  let blocks = document.blocks(pixivMarkup: true)
  let image = Data([0xFF, 0xD8, 0xFF, 0xD9])
  let references = NovelEPUB.illustrations(in: blocks)
  #expect(references == [.uploaded("10"), .artwork(id: 12, page: 2), .uploaded("11")])
  let bytes = try NovelEPUB.encode(
    title: "Story <One>", creator: "A & B", sourceURL: Novel.pixivURL(id: 21), blocks: blocks,
    images: [.uploaded("10"): image, .uploaded("11"): Data("bad image".utf8)])
  try #require(bytes.count >= 38)
  #expect(bytes.prefix(4) == Data([0x50, 0x4b, 0x03, 0x04]))
  #expect(bytes[8..<10] == Data([0, 0]))
  #expect(bytes[28..<30] == Data([0, 0]))
  #expect(String(decoding: bytes[30..<38], as: UTF8.self) == "mimetype")

  let archive = try Archive(data: bytes, accessMode: .read)
  func member(_ path: String) throws -> Data {
    var data = Data()
    _ = try archive.extract(try #require(archive[path])) { data.append($0) }
    return data
  }
  #expect(try member("mimetype") == Data("application/epub+zip".utf8))
  #expect(try member("EPUB/images/illustration-1.jpg") == image)
  #expect(archive["EPUB/images/illustration-2.jpg"] == nil)
  let package = try member("EPUB/package.opf")
  let content = try member("EPUB/content.xhtml")
  let nav = try member("EPUB/nav.xhtml")
  for xml in [try member("META-INF/container.xml"), package, content, nav] {
    #expect(XMLParser(data: xml).parse())
  }
  let opf = String(decoding: package, as: UTF8.self)
  #expect(opf.contains("<dc:title>Story &lt;One&gt;</dc:title>"))
  #expect(opf.contains("<dc:creator>A &amp; B</dc:creator>"))
  #expect(opf.contains("media-type=\"image/jpeg\""))
  let markup = String(decoding: content, as: UTF8.self)
  #expect(markup.contains("<rt>ほし</rt>"))
  #expect(markup.contains("a=1&amp;b=2"))
  #expect(markup.contains("href=\"#page-1\""))
  #expect(markup.contains("https://www.pixiv.net/artworks/12"))
  #expect(markup.contains("插图暂不可用"))
  #expect(String(decoding: nav, as: UTF8.self).contains("content.xhtml#chapter-0"))
}
