import Foundation
import ZIPFoundation

public enum NovelEPUB {
  public enum Illustration: Hashable, Sendable {
    case uploaded(String)
    case artwork(id: Int64, page: Int)

    fileprivate init?(_ content: NovelBlock.Content) {
      switch content {
      case .uploadedImage(let id): self = .uploaded(id)
      case .artwork(let id, let page): self = .artwork(id: id, page: page)
      default: return nil
      }
    }
  }

  public static func illustrations(in blocks: [NovelBlock]) -> [Illustration] {
    var seen = Set<Illustration>()
    return blocks.compactMap { Illustration($0.content) }.filter { seen.insert($0).inserted }
  }

  public static func encode(
    title: String, creator: String, sourceURL: URL?, blocks: [NovelBlock],
    images: [Illustration: Data] = [:]
  ) throws -> Data {
    let archive = try Archive(accessMode: .create)
    try add("mimetype", text: "application/epub+zip", to: archive, compression: .none)
    try add("META-INF/container.xml", text: containerXML, to: archive)

    let attachments = illustrations(in: blocks).compactMap { image -> (Illustration, Data)? in
      guard let bytes = images[image], bytes.starts(with: [0xFF, 0xD8, 0xFF]) else { return nil }
      return (image, bytes)
    }
    var namedImages: [Illustration: String] = [:]
    var manifest = ""
    for (index, image) in attachments.enumerated() {
      try Task.checkCancellation()
      let name = "images/illustration-\(index + 1).jpg"
      namedImages[image.0] = name
      manifest += "<item id=\"image-\(index + 1)\" href=\"\(name)\" media-type=\"image/jpeg\"/>\n"
      try add("EPUB/" + name, data: image.1, to: archive, compression: .none)
    }

    let identifier = escape(sourceURL?.absoluteString ?? "urn:uuid:\(UUID().uuidString.lowercased())")
    let safeTitle = escape(title.isEmpty ? "小说" : title)
    let safeCreator = escape(creator)
    let authorMetadata = creator.isEmpty ? "" : "<dc:creator>\(safeCreator)</dc:creator>"
    let modified = ISO8601DateFormatter().string(from: Date())
    let source = sourceURL.map { "<dc:source>\(escape($0.absoluteString))</dc:source>" } ?? ""
    let opf = """
      <?xml version="1.0" encoding="utf-8"?>
      <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="book-id">
      <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
      <dc:identifier id="book-id">\(identifier)</dc:identifier>
      <dc:title>\(safeTitle)</dc:title><dc:language>und</dc:language>
      \(authorMetadata)\(source)
      <meta property="dcterms:modified">\(modified)</meta>
      </metadata>
      <manifest>
      <item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>
      <item id="body" href="content.xhtml" media-type="application/xhtml+xml"/>
      \(manifest)</manifest>
      <spine><itemref idref="body"/></spine>
      </package>
      """
    try add("EPUB/package.opf", text: opf, to: archive)

    let pages = Set(blocks.compactMap { block -> Int? in
      if case .pageBreak(let page) = block.content { return page }
      return nil
    }).union([1])
    var contents = "<h1 id=\"start\">\(safeTitle)</h1><span epub:type=\"pagebreak\" id=\"page-1\"/>\n"
    if !creator.isEmpty { contents += "<p>\(safeCreator)</p>\n" }
    var links = "<li><a href=\"content.xhtml#start\">\(safeTitle)</a></li>\n"
    for block in blocks {
      try Task.checkCancellation()
      if case .chapter(let heading) = block.content {
        let title = escape(heading)
        let anchor = "chapter-\(block.id)"
        contents += "<h2 id=\"\(anchor)\">\(title)</h2>\n"
        links += "<li><a href=\"content.xhtml#\(anchor)\">\(title)</a></li>\n"
      } else {
        contents += render(block.content, pages: pages, namedImages: namedImages) + "\n"
      }
    }
    try add("EPUB/content.xhtml", text: xhtml(title: safeTitle, body: contents), to: archive)
    try add("EPUB/nav.xhtml", text: xhtml(
      title: safeTitle, body: "<nav epub:type=\"toc\" id=\"toc\"><h1>目录</h1><ol>\(links)</ol></nav>"),
      to: archive)
    guard let data = archive.data else { throw CocoaError(.fileWriteUnknown) }
    return data
  }

  private static let containerXML = """
    <?xml version="1.0" encoding="utf-8"?>
    <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
    <rootfiles><rootfile full-path="EPUB/package.opf" media-type="application/oebps-package+xml"/></rootfiles>
    </container>
    """

  private static func xhtml(title: String, body: String) -> String {
    """
    <?xml version="1.0" encoding="utf-8"?>
    <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="und">
    <head><title>\(title)</title><style>img { max-width: 100%; height: auto; }</style></head>
    <body>\(body)</body></html>
    """
  }

  private static func render(
    _ content: NovelBlock.Content, pages: Set<Int>, namedImages: [Illustration: String]
  ) -> String {
    switch content {
    case .paragraph(let parts):
      let text = parts.map { part -> String in
        switch part {
        case .text(let text): return escape(text)
        case .ruby(let text, let annotation):
          return "<ruby>\(escape(text))<rp>(</rp><rt>\(escape(annotation))</rt><rp>)</rp></ruby>"
        case .link(let label, let url):
          return "<a href=\"\(escape(url.absoluteString))\">\(escape(label))</a>"
        }
      }.joined()
      return "<p>\(text.isEmpty ? "<br/>" : text)</p>"
    case .pageBreak(let number):
      return "<hr/><span epub:type=\"pagebreak\" id=\"page-\(number)\"/>"
    case .jump(let number):
      return pages.contains(number)
        ? "<p><a href=\"#page-\(number)\">跳到第 \(number) 页</a></p>"
        : "<p>第 \(number) 页</p>"
    case .uploadedImage, .artwork:
      if let key = Illustration(content), let image = namedImages[key] {
        return "<figure><img src=\"\(image)\" alt=\"小说插图\"/></figure>"
      }
      if case .artwork(let id, _) = content {
        return "<p><a href=\"https://www.pixiv.net/artworks/\(id)\">打开 Pixiv 插图</a></p>"
      }
      return "<p>插图暂不可用</p>"
    case .chapter: return ""
    }
  }

  private static func add(
    _ path: String, text: String, to archive: Archive, compression: CompressionMethod = .deflate
  ) throws {
    try add(path, data: Data(text.utf8), to: archive, compression: compression)
  }

  private static func add(
    _ path: String, data: Data, to archive: Archive, compression: CompressionMethod
  ) throws {
    try archive.addEntry(
      with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: compression
    ) { position, count in
      try Task.checkCancellation()
      let start = Int(position)
      return data.subdata(in: start..<(start + count))
    }
  }

  private static func escape(_ value: String) -> String {
    let valid = value.unicodeScalars.filter { scalar in
      switch scalar.value {
      case 0x09, 0x0A, 0x0D, 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF: true
      default: false
      }
    }
    return String(String.UnicodeScalarView(valid))
      .replacingOccurrences(of: "&", with: "&amp;")
      .replacingOccurrences(of: "<", with: "&lt;")
      .replacingOccurrences(of: ">", with: "&gt;")
      .replacingOccurrences(of: "\"", with: "&quot;")
      .replacingOccurrences(of: "'", with: "&apos;")
  }
}
