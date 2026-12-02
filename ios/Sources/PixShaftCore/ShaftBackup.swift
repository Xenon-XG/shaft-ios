import Foundation

public enum SearchScope: String, CaseIterable, Codable, Sendable {
  case artwork, novel, artist
}

public struct RememberedSearch: Codable, Equatable, Identifiable, Sendable {
  public let text: String
  public var pinned: Bool
  public var exactTag: Bool?
  public var tagTranslation: String?
  public var updatedAt: Date?
  public var id: String { text }

  public init(
    text: String, pinned: Bool, exactTag: Bool? = nil, tagTranslation: String? = nil,
    updatedAt: Date? = nil
  ) {
    self.text = text
    self.pinned = pinned
    self.exactTag = exactTag
    self.tagTranslation = tagTranslation
    self.updatedAt = updatedAt
  }
}

public enum ShaftBackupError: Equatable, LocalizedError {
  case invalidBackup
  case unsupportedVersion
  case tooLarge

  public var errorDescription: String? {
    switch self {
    case .invalidBackup: "无法读取这份备份。请选择 Shaft 导出的 JSON 或 gzip 备份。"
    case .unsupportedVersion: "这份备份需要更新版本的 PixShaft。"
    case .tooLarge: "备份文件超过 128 MB。"
    }
  }
}

public struct ShaftBackup: Sendable {
  public struct Preferences: Codable, Equatable, Sendable {
    public let appearance: String
    public let accent: String
    public let tabletTwoPane: Bool
    public let recordHistory: Bool

    public let galleryLayout: String?
    public let galleryColumns: Int?

    public init(
      appearance: String, accent: String, tabletTwoPane: Bool, recordHistory: Bool,
      galleryLayout: String? = nil, galleryColumns: Int? = nil
    ) {
      self.galleryLayout = galleryLayout
      self.galleryColumns = galleryColumns
      self.appearance = appearance
      self.accent = accent
      self.tabletTwoPane = tabletTwoPane
      self.recordHistory = recordHistory
    }
  }

  public let preferences: Preferences?
  public let contentFilter: ContentFilter?
  public let pinnedArtists: [PinnedArtist]?
  public let searches: [String: [RememberedSearch]]?
  public let history: [HistoryEntry]?

  public init(
    preferences: Preferences? = nil, contentFilter: ContentFilter? = nil,
    pinnedArtists: [PinnedArtist]? = nil, searches: [String: [RememberedSearch]]? = nil,
    history: [HistoryEntry]? = nil
  ) {
    self.preferences = preferences
    self.contentFilter = contentFilter
    self.pinnedArtists = pinnedArtists
    self.searches = searches
    self.history = history
  }

  public func encode(compressed: Bool = false) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(Native(self))
    guard data.count <= GzipBackup.maximumSize else { throw ShaftBackupError.tooLarge }
    return compressed ? try GzipBackup.encode(data) : data
  }

  public static func read(from file: URL) throws -> ShaftBackup {
    let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
    if values.isRegularFile == false { throw ShaftBackupError.invalidBackup }
    if let size = values.fileSize, size > GzipBackup.maximumSize { throw ShaftBackupError.tooLarge }
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var contents = Data()
    while let chunk = try handle.read(upToCount: 256 * 1_024), !chunk.isEmpty {
      try Task.checkCancellation()
      guard contents.count <= GzipBackup.maximumSize - chunk.count else {
        throw ShaftBackupError.tooLarge
      }
      contents.append(chunk)
    }
    try Task.checkCancellation()
    do {
      return try read(contents)
    } catch is DecodingError {
      throw ShaftBackupError.invalidBackup
    }
  }

  public static func read(_ source: Data) throws -> ShaftBackup {
    guard source.count <= GzipBackup.maximumSize else { throw ShaftBackupError.tooLarge }
    let data = source.starts(with: [0x1f, 0x8b]) ? try GzipBackup.decode(source) : source
    let decoder = JSONDecoder()
    let header = try decoder.decode(Header.self, from: data)
    if let version = header.pixShaftVersion {
      guard version == 1 else { throw ShaftBackupError.unsupportedVersion }
      let native = try decoder.decode(Native.self, from: data)
      return ShaftBackup(
        preferences: native.preferences, contentFilter: native.contentFilter,
        pinnedArtists: native.pinnedArtists, searches: native.searches, history: native.history)
    }
    let filter = try? ContentFilterBackup.importing(data, into: ContentFilter())
    let pinned = try? PinnedArtistsBackup.restore(data, into: [])
    let history = try? BrowsingHistory.readBackup(data)
    let searches = (try? decoder.decode(AndroidSearchBackup.self, from: data))?.searches
    guard filter != nil || pinned != nil || history != nil || searches != nil else {
      throw ShaftBackupError.invalidBackup
    }
    return ShaftBackup(contentFilter: filter, pinnedArtists: pinned, searches: searches, history: history)
  }

  private struct Header: Decodable { let pixShaftVersion: Int? }

  private struct Native: Codable {
    let pixShaftVersion: Int
    let preferences: Preferences?
    let contentFilter: ContentFilter?
    let pinnedArtists: [PinnedArtist]?
    let searches: [String: [RememberedSearch]]?
    let history: [HistoryEntry]?

    init(_ backup: ShaftBackup) {
      pixShaftVersion = 1
      preferences = backup.preferences
      contentFilter = backup.contentFilter
      pinnedArtists = backup.pinnedArtists
      searches = backup.searches
      history = backup.history
    }
  }

  private struct AndroidSearchBackup: Decodable {
    struct Entry: Decodable {
      let keyword: String?
      let searchType: Int
      let searchTime: Int64?
      let pinned: Bool?

      var scope: SearchScope? {
        switch searchType {
        case 0, 1: .artwork
        case 2, 3: .artist
        case 4: .novel
        default: nil
        }
      }
    }

    let searchEntityList: [Entry]

    var searches: [String: [RememberedSearch]] {
      var result: [String: [RememberedSearch]] = [:]
      for entry in searchEntityList.sorted(by: { ($0.searchTime ?? 0) > ($1.searchTime ?? 0) }) {
        if let scope = entry.scope, let keyword = entry.keyword {
          let date = entry.searchTime.flatMap { $0 > 0 ? Date(timeIntervalSince1970: Double($0) / 1_000) : nil }
          result[scope.rawValue, default: []].append(
            RememberedSearch(text: keyword, pinned: entry.pinned == true, updatedAt: date))
        }
      }
      return result
    }
  }
}
