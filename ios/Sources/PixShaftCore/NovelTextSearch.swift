import Foundation

/// Match the text that the reader displays, including ruby readings and link labels.
public struct NovelTextSearch: Equatable, Sendable {
  public var query: String
  public var regularExpression: Bool
  public var caseSensitive: Bool

  public init(query: String = "", regularExpression: Bool = false, caseSensitive: Bool = false) {
    self.query = query
    self.regularExpression = regularExpression
    self.caseSensitive = caseSensitive
  }

  public struct Hit: Identifiable, Equatable, Sendable {
    public let id: Int
    public let blockID: Int
    public let range: Range<String.Index>
    public let leading: String
    public let excerpt: String
    public let trailing: String
    public let fractionInBlock: Double
  }

  public struct Results: Sendable {
    public let hits: [Hit]
    public let byBlock: [Int: [Hit]]
    public let truncated: Bool

    fileprivate init(hits: [Hit], truncated: Bool) {
      self.hits = hits
      self.byBlock = Dictionary(grouping: hits, by: \.blockID)
      self.truncated = truncated
    }

    public func firstIndex(startingAt blockID: Int) -> Int? {
      hits.first { $0.blockID >= blockID }?.id ?? hits.first?.id
    }
  }

  public enum Failure: LocalizedError {
    case invalidPattern
    case timedOut

    public var errorDescription: String? {
      switch self {
      case .invalidPattern: "正则表达式格式有误"
      case .timedOut: "匹配超时，请简化正则表达式"
      }
    }
  }

  public func find(in blocks: [NovelBlock]) throws -> Results {
    guard !query.isEmpty else { return Results(hits: [], truncated: false) }
    let pattern = regularExpression ? query : NSRegularExpression.escapedPattern(for: query)
    guard let expression = try? NSRegularExpression(
      pattern: pattern, options: caseSensitive ? [] : [.caseInsensitive]
    ) else { throw Failure.invalidPattern }

    var hits: [Hit] = []
    for block in blocks {
      try Task.checkCancellation()
      let text: String
      switch block.content {
      case .chapter(let title):
        text = title
      case .paragraph(let parts):
        text = parts.map(\.readerText).joined()
      default:
        continue
      }
      guard !text.isEmpty else { continue }
      let fullRange = NSRange(text.startIndex..., in: text)
      let deadline = ContinuousClock.now + .seconds(2)
      var timedOut = false
      var truncated = false
      expression.enumerateMatches(in: text, options: [.reportProgress], range: fullRange) { result, flags, stop in
        if Task.isCancelled {
          stop.pointee = true
          return
        }
        if regularExpression, flags.contains(.progress), ContinuousClock.now >= deadline {
          timedOut = true
          stop.pointee = true
          return
        }
        guard let result, result.range.length > 0, let range = Range(result.range, in: text) else { return }
        if hits.count == 2_000 {
          truncated = true
          stop.pointee = true
          return
        }
        let before = text[..<range.lowerBound].suffix(18)
        let after = text[range.upperBound...].prefix(18)
        let excerpt = text[range].prefix(48)
        let midpoint = Double(result.range.location) + Double(result.range.length) / 2
        hits.append(Hit(
          id: hits.count, blockID: block.id, range: range,
          leading: (before.startIndex == text.startIndex ? "" : "…") + before,
          excerpt: String(excerpt) + (excerpt.endIndex == range.upperBound ? "" : "…"),
          trailing: after + (after.endIndex == text.endIndex ? "" : "…"),
          fractionInBlock: midpoint / Double(fullRange.length)))
      }
      try Task.checkCancellation()
      if timedOut { throw Failure.timedOut }
      if truncated { return Results(hits: hits, truncated: true) }
    }
    return Results(hits: hits, truncated: false)
  }
}

extension NovelText {
  public var readerText: String {
    switch self {
    case .text(let value), .link(let value, _): value
    case .ruby(let value, let reading): "\(value)（\(reading)）"
    }
  }
}
