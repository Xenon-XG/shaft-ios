import Foundation

public struct ReadingPoint: Codable, Equatable, Sendable {
  public enum Kind: String, Codable, Sendable {
    case novel, manga
  }

  public let key: String
  public let kind: Kind
  public let pixivID: Int64?
  public let title: String
  public let position: Int
  public let count: Int

  public var id: String { kind.rawValue + ":" + key }

  public var fraction: Double {
    count <= 1 ? 1 : Double(position) / Double(count - 1)
  }

  public init?(key: String, kind: Kind, pixivID: Int64? = nil, title: String, position: Int, count: Int) {
    guard !key.isEmpty, position >= 0, position < count else { return nil }
    self.key = key
    self.kind = kind
    self.pixivID = pixivID
    self.title = title
    self.position = position
    self.count = count
  }
}

public struct ReadingStatistics: Codable, Sendable {
  public struct Entry: Codable, Identifiable, Sendable {
    public fileprivate(set) var point: ReadingPoint
    public fileprivate(set) var firstRead: Date
    public fileprivate(set) var lastRead: Date
    public fileprivate(set) var furthest: Double
    public fileprivate(set) var opens: Int = 0
    public fileprivate(set) var changes: Int = 0
    public fileprivate(set) var seconds: Double = 0
    public var id: String { point.id }
  }

  public struct Day: Codable, Sendable {
    public fileprivate(set) var novelSeconds: Double = 0
    public fileprivate(set) var mangaSeconds: Double = 0
    public var seconds: Double { novelSeconds + mangaSeconds }
  }

  public private(set) var entries: [String: Entry] = [:]
  public private(set) var days: [String: Day] = [:]

  public init() {}

  public mutating func add(
    _ point: ReadingPoint, furthest: Double, seconds: Double, changes: Int, opened: Bool,
    endingAt end: Date, calendar: Calendar = .current
  ) {
    guard seconds.isFinite, seconds >= 0, changes >= 0, furthest.isFinite else { return }
    let start = end.addingTimeInterval(-seconds)
    let progress = min(1, max(point.fraction, furthest))
    var entry = entries[point.id] ?? Entry(point: point, firstRead: start, lastRead: end, furthest: 0)
    if end >= entry.lastRead {
      entry.point = point
      entry.lastRead = end
    }
    entry.firstRead = min(entry.firstRead, start)
    entry.furthest = max(entry.furthest, progress)
    entry.opens += opened ? 1 : 0
    entry.changes += changes
    entry.seconds += seconds
    entries[point.id] = entry

    var cursor = start
    while cursor < end, let interval = calendar.dateInterval(of: .day, for: cursor) {
      let until = min(interval.end, end)
      guard until > cursor else { break }
      let key = Self.dayKey(at: cursor, calendar: calendar)
      let duration = until.timeIntervalSince(cursor)
      switch point.kind {
      case .novel: days[key, default: Day()].novelSeconds += duration
      case .manga: days[key, default: Day()].mangaSeconds += duration
      }
      cursor = until
    }
  }

  public static func dayKey(at date: Date, calendar: Calendar = .current) -> String {
    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = calendar.timeZone
    let day = gregorian.dateComponents([.year, .month, .day], from: date)
    return String(format: "%04d-%02d-%02d", day.year ?? 0, day.month ?? 0, day.day ?? 0)
  }
}
