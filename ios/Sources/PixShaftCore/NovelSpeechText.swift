import Foundation

public enum NovelSpeechText {
  public struct Segment: Equatable, Sendable {
    public let blockID: Int
    public let text: String
  }

  public static func segments(
    from blocks: [NovelBlock], startingAt blockID: Int, maxCharacters: Int = 1_800
  ) -> [Segment] {
    let limit = max(1, maxCharacters)
    return blocks.lazy.filter { $0.id >= blockID }.flatMap { block -> [Segment] in
      guard !Task.isCancelled else { return [] }
      let text: String
      switch block.content {
      case .chapter(let title):
        text = title
      case .paragraph(let parts):
        text = parts.map { part in
          switch part {
          case .text(let value), .link(let value, _): value
          case .ruby(let value, let reading): reading.isEmpty ? value : reading
          }
        }.joined()
      default:
        return []
      }
      return chunks(text, limit: limit).map { Segment(blockID: block.id, text: $0) }
    }
  }

  private static let punctuation: Set<Character> = ["。", "！", "？", "；", "、", "!", "?", ";", ".", "\n"]

  private static func chunks(_ text: String, limit: Int) -> [String] {
    var result: [String] = []
    var start = text.startIndex
    while start < text.endIndex {
      while start < text.endIndex, text[start].isWhitespace { text.formIndex(after: &start) }
      guard start < text.endIndex else { break }
      let hardEnd = text.index(start, offsetBy: limit, limitedBy: text.endIndex) ?? text.endIndex
      let end: String.Index
      if hardEnd < text.endIndex,
        let boundary = text[start..<hardEnd].lastIndex(where: { punctuation.contains($0) || $0.isWhitespace }),
        text.distance(from: start, to: boundary) >= limit / 2
      {
        end = text.index(after: boundary)
      } else {
        end = hardEnd
      }
      let part = text[start..<end].trimmingCharacters(in: .whitespacesAndNewlines)
      if !part.isEmpty { result.append(part) }
      start = end
    }
    return result
  }
}
