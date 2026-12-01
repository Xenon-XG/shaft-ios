import Foundation

enum NovelMarkup {
  private static let structural = try! NSRegularExpression(
    pattern:
      #"\[(newpage|chapter:([^\]]+)|jump:([0-9]+)|uploadedimage:([0-9]+)|pixivimage:([0-9]+)(?:-([0-9]+))?)\]"#
  )
  private static let inline = try! NSRegularExpression(
    pattern: #"\[\[(jumpuri|rb):([^>\]]+)>([^\]]+)\]\]"#)

  static func blocks(in text: String, pixivMarkup: Bool) -> [NovelBlock] {
    let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
      .replacingOccurrences(of: "\r", with: "\n")
      .split(separator: "\n", omittingEmptySubsequences: false)
    var contents: [NovelBlock.Content] = []
    var page = 1
    for line in lines {
      let value = String(line)
      if !pixivMarkup {
        contents.append(.paragraph([.text(value)]))
        continue
      }
      let matches = structural.matches(
        in: value, range: NSRange(value.startIndex..., in: value))
      var previous = value.startIndex
      for match in matches {
        guard let matchRange = Range(match.range, in: value) else { continue }
        appendParagraph(String(value[previous..<matchRange.lowerBound]), to: &contents)
        if let title = capture(2, from: match, in: value) {
          contents.append(.chapter(title.trimmingCharacters(in: .whitespaces)))
        } else if let target = capture(3, from: match, in: value).flatMap(Int.init), target > 0 {
          contents.append(.jump(target))
        } else if let image = capture(4, from: match, in: value) {
          contents.append(.uploadedImage(image))
        } else if let work = capture(5, from: match, in: value).flatMap(Int64.init), work > 0 {
          let index = capture(6, from: match, in: value).flatMap(Int.init) ?? 1
          contents.append(.artwork(work, page: max(index, 1)))
        } else if value[matchRange] == "[newpage]" {
          page += 1
          contents.append(.pageBreak(page))
        } else {
          appendParagraph(String(value[matchRange]), to: &contents)
        }
        previous = matchRange.upperBound
      }
      let rest = String(value[previous...])
      if matches.isEmpty || !rest.trimmingCharacters(in: .whitespaces).isEmpty {
        contents.append(.paragraph(spans(in: rest)))
      }
    }
    return contents.enumerated().map { NovelBlock(id: $0.offset, content: $0.element) }
  }

  private static func appendParagraph(_ text: String, to contents: inout [NovelBlock.Content]) {
    if !text.trimmingCharacters(in: .whitespaces).isEmpty {
      contents.append(.paragraph(spans(in: text)))
    }
  }

  private static func spans(in text: String) -> [NovelText] {
    guard text.contains("[[") else { return [.text(text)] }
    let matches = inline.matches(in: text, range: NSRange(text.startIndex..., in: text))
    var parts: [NovelText] = []
    var previous = text.startIndex
    for match in matches {
      guard let range = Range(match.range, in: text),
        let tag = capture(1, from: match, in: text),
        let label = capture(2, from: match, in: text),
        let target = capture(3, from: match, in: text)
      else { continue }
      if previous < range.lowerBound {
        parts.append(.text(String(text[previous..<range.lowerBound])))
      }
      if tag == "rb" {
        parts.append(.ruby(label, target))
      } else if let url = URL(string: target), let host = url.host, !host.isEmpty,
        url.scheme == "https" || url.scheme == "http", url.user == nil, url.password == nil
      {
        parts.append(.link(label, url))
      } else {
        parts.append(.text(label))
      }
      previous = range.upperBound
    }
    if previous < text.endIndex { parts.append(.text(String(text[previous...]))) }
    return parts
  }

  private static func capture(_ index: Int, from match: NSTextCheckingResult, in text: String)
    -> String?
  {
    Range(match.range(at: index), in: text).map { String(text[$0]) }
  }
}
