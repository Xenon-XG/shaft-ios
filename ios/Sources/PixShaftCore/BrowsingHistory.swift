import Foundation

public struct HistoryEntry: Codable, Equatable, Identifiable, Sendable {
  public enum Kind: String, CaseIterable, Codable, Sendable {
    case artwork, novel, artist
  }

  public let kind: Kind
  public let targetID: Int64
  public let title: String
  public let thumbnail: URL?
  public let date: Date
  public let artworkKind: ArtworkKind?

  public var id: String { "\(kind.rawValue)-\(targetID)" }

  public var link: PixivWorkLink {
    switch kind {
    case .artwork: .artwork(targetID)
    case .novel: .novel(targetID)
    case .artist: .artist(targetID)
    }
  }

  public init(
    kind: Kind, targetID: Int64, title: String, thumbnail: URL?, date: Date = .now,
    artworkKind: ArtworkKind? = nil
  ) {
    self.kind = kind
    self.targetID = targetID
    self.title = title
    self.thumbnail = thumbnail?.pixivDisplayImage
    self.date = date
    self.artworkKind = kind == .artwork ? artworkKind : nil
  }
}

public actor BrowsingHistory {
  private let file: URL
  private var cached: [HistoryEntry]?

  public init(file: URL) { self.file = file }

  public func entries() throws -> [HistoryEntry] {
    if let cached { return cached }
    guard FileManager.default.fileExists(atPath: file.path) else { return [] }
    let backup = try JSONDecoder().decode(NativeBackup.self, from: Data(contentsOf: file))
    let records = Self.merge([], with: backup.entries)
    cached = records
    return records
  }

  public func record(_ entry: HistoryEntry) throws -> [HistoryEntry] {
    try persist(Self.merge(entries(), with: [entry]))
  }

  public func remove(id: String) throws -> [HistoryEntry] {
    try persist(entries().filter { $0.id != id })
  }

  public func clear() throws -> [HistoryEntry] {
    try persist([])
  }

  public func acknowledge(_ uploaded: [HistoryEntry]) throws {
    let sent = Dictionary(uploaded.map { ($0.id, $0) }, uniquingKeysWith: { _, last in last })
    let pending = try entries()
    let remaining = pending.filter { sent[$0.id] != $0 }
    if remaining.count != pending.count { _ = try persist(remaining) }
  }

  public func export() throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(NativeBackup(entries: entries()))
  }

  public func restore(_ data: Data) throws -> [HistoryEntry] {
    try merge(Self.readBackup(data))
  }

  public func merge(_ records: [HistoryEntry]) throws -> [HistoryEntry] {
    try persist(Self.merge(entries(), with: records))
  }

  public static func readBackup(_ data: Data) throws -> [HistoryEntry] {
    let decoder = JSONDecoder()
    if let native = try? decoder.decode(NativeBackup.self, from: data) {
      return native.entries
    }
    let android = try decoder.decode(AndroidBackup.self, from: data)
    guard android.containsHistory else { throw CocoaError(.fileReadCorruptFile) }
    return android.entries
  }

  private func persist(_ records: [HistoryEntry]) throws -> [HistoryEntry] {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(NativeBackup(entries: records)).write(to: file, options: .atomic)
    cached = records
    return records
  }

  static func merge(_ existing: [HistoryEntry], with updates: [HistoryEntry])
    -> [HistoryEntry]
  {
    var records: [String: HistoryEntry] = [:]
    for entry in existing + updates where entry.targetID > 0 {
      if let prior = records[entry.id], prior.date > entry.date { continue }
      records[entry.id] = HistoryEntry(
        kind: entry.kind, targetID: entry.targetID, title: entry.title,
        thumbnail: entry.thumbnail, date: entry.date, artworkKind: entry.artworkKind)
    }
    return records.values.sorted {
      if $0.date != $1.date { return $0.date > $1.date }
      return $0.id < $1.id
    }
  }

  private struct NativeBackup: Codable {
    let entries: [HistoryEntry]
  }
}

private struct AndroidBackup: Decodable {
  struct Work: Decodable {
    let illustID: Int64
    let illustJson: String?
    let time: Double
    let type: Int?
  }

  struct Creator: Decodable {
    let id: Int64
    let json: String?
    let updatedTime: Double
  }

  let illustHistory: [Work]?
  let illustHistoryEntityList: [Work]?
  let userHistory: [Creator]?

  var containsHistory: Bool {
    illustHistory != nil || illustHistoryEntityList != nil || userHistory != nil
  }

  var entries: [HistoryEntry] {
    let works = (illustHistory ?? illustHistoryEntityList ?? []).map {
      HistoryEntry.androidPreview(
        kind: $0.type == 1 ? .novel : .artwork, id: $0.illustID,
        time: $0.time, json: $0.illustJson)
    }
    return works
      + (userHistory ?? []).map {
        HistoryEntry.androidPreview(kind: .artist, id: $0.id, time: $0.updatedTime, json: $0.json)
      }
  }
}

extension HistoryEntry {
  static func androidPreview(kind: HistoryEntry.Kind, id: Int64, time: Double, json: String?)
    -> HistoryEntry
  {
    struct Preview: Decodable {
      struct Images: Decodable {
        let medium: URL?
        let square_medium: URL?
      }
      let title: String?
      let name: String?
      let image_urls: Images?
      let profile_image_urls: Images?
    }
    let metadata = json.flatMap { try? JSONDecoder().decode(Preview.self, from: Data($0.utf8)) }
    let cover =
      metadata?.image_urls?.square_medium ?? metadata?.image_urls?.medium
      ?? metadata?.profile_image_urls?.medium
    return HistoryEntry(
      kind: kind, targetID: id, title: metadata?.title ?? metadata?.name ?? "Pixiv \(id)",
      thumbnail: cover, date: Date(timeIntervalSince1970: time / 1_000))
  }
}
