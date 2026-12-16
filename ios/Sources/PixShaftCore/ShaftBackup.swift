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
  public var options: SearchOptions?
  public var id: String { text }
  public var hasFilters: Bool { options.map { $0 != SearchOptions() } ?? false }

  public init(
    text: String, pinned: Bool, exactTag: Bool? = nil, tagTranslation: String? = nil,
    updatedAt: Date? = nil, options: SearchOptions? = nil
  ) {
    self.text = text
    self.pinned = pinned
    self.exactTag = exactTag
    self.tagTranslation = tagTranslation
    self.updatedAt = updatedAt
    self.options = options
  }

  private enum CodingKeys: String, CodingKey {
    case text, pinned, exactTag, tagTranslation, updatedAt, options
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    text = try values.decode(String.self, forKey: .text)
    pinned = try values.decode(Bool.self, forKey: .pinned)
    exactTag = try values.decodeIfPresent(Bool.self, forKey: .exactTag)
    tagTranslation = try values.decodeIfPresent(String.self, forKey: .tagTranslation)
    updatedAt = try values.decodeIfPresent(Date.self, forKey: .updatedAt)
    // A missing preset (old backup), or a future enum case, must not
    // make the complete history/backup unreadable.
    options = try? values.decode(SearchOptions.self, forKey: .options)
  }

  public func restoredOptions(in scope: SearchScope, signedIn: Bool) -> SearchOptions {
    var value = options ?? SearchOptions()
    if options == nil && exactTag == true { value.match = .exactTag }
    return value.available(in: scope, signedIn: signedIn)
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
    public let appearance: String?
    public let accent: String?
    public let tabletTwoPane: Bool?
    public let recordHistory: Bool?

    public let galleryLayout: String?
    public let galleryColumns: Int?
    public let aiVisibility: ContentFilter.AIVisibility?

    public init(
      appearance: String? = nil, accent: String? = nil, tabletTwoPane: Bool? = nil,
      recordHistory: Bool? = nil, galleryLayout: String? = nil, galleryColumns: Int? = nil,
      aiVisibility: ContentFilter.AIVisibility? = nil
    ) {
      self.galleryLayout = galleryLayout
      self.galleryColumns = galleryColumns
      self.appearance = appearance
      self.accent = accent
      self.tabletTwoPane = tabletTwoPane
      self.recordHistory = recordHistory
      self.aiVisibility = aiVisibility
    }
  }

  public let preferences: Preferences?
  public let contentFilter: ContentFilter?
  public let pinnedArtists: [PinnedArtist]?
  public let searches: [String: [RememberedSearch]]?
  public let history: [HistoryEntry]?
  public let savedCollections: [ShaftSavedCollection]?
  public let readLater: ShaftReadLaterBackup?
  public let synonyms: TagSynonymDictionary?

  public init(
    preferences: Preferences? = nil, contentFilter: ContentFilter? = nil,
    pinnedArtists: [PinnedArtist]? = nil, searches: [String: [RememberedSearch]]? = nil,
    history: [HistoryEntry]? = nil, savedCollections: [ShaftSavedCollection]? = nil,
    readLater: ShaftReadLaterBackup? = nil, synonyms: TagSynonymDictionary? = nil
  ) {
    self.preferences = preferences
    self.contentFilter = contentFilter
    self.pinnedArtists = pinnedArtists
    self.searches = searches
    self.history = history
    self.savedCollections = savedCollections
    self.readLater = readLater
    self.synonyms = synonyms
  }

  public func encode(compressed: Bool = false) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let data = try encoder.encode(Native(self))
    guard data.count <= GzipBackup.maximumSize else { throw ShaftBackupError.tooLarge }
    return compressed ? try GzipBackup.encode(data) : data
  }

  public static func read(from file: URL) throws -> ShaftBackup {
    do {
      return try read(fileContents(at: file, maximumBytes: GzipBackup.maximumSize))
    } catch is DecodingError {
      throw ShaftBackupError.invalidBackup
    }
  }

  static func fileContents(at file: URL, maximumBytes: Int) throws -> Data {
    let values = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
    if values.isRegularFile == false { throw ShaftBackupError.invalidBackup }
    if let size = values.fileSize, size > maximumBytes { throw ShaftBackupError.tooLarge }
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    var contents = Data()
    while let chunk = try handle.read(upToCount: 256 * 1_024), !chunk.isEmpty {
      try Task.checkCancellation()
      guard contents.count <= maximumBytes - chunk.count else {
        throw ShaftBackupError.tooLarge
      }
      contents.append(chunk)
    }
    try Task.checkCancellation()
    return contents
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
        pinnedArtists: native.pinnedArtists, searches: native.searches, history: native.history,
        savedCollections: native.savedCollections, readLater: native.readLater,
        synonyms: try native.synonyms.map(TagSynonymDictionary.read))
    }
    var filter = try? ContentFilterBackup.importing(data, into: ContentFilter())
    let pinned = try? PinnedArtistsBackup.restore(data, into: [])
    var history = try? BrowsingHistory.readBackup(data)
    let searches = (try? decoder.decode(AndroidSearchBackup.self, from: data))?.searches
    let settings = (try? decoder.decode(AndroidSettingsBackup.self, from: data))?.settings?.preferences
    let collections = (try? decoder.decode(AndroidSavedCollections.self, from: data))?.collections
    let transfer = try decoder.decode(TransferEnvelope.self, from: data).transferRecords
    let saved = transfer?.merge(history: &history, filter: &filter)
    let synonyms = try transfer?.synonyms.flatMap { text in
      text.isEmpty ? nil : try TagSynonymDictionary.read(Data(text.utf8))
    }
    guard filter != nil || pinned != nil || history != nil || searches != nil || settings != nil
      || collections != nil || saved != nil || synonyms != nil else {
      throw ShaftBackupError.invalidBackup
    }
    return ShaftBackup(
      preferences: settings, contentFilter: filter, pinnedArtists: pinned, searches: searches,
      history: history, savedCollections: collections, readLater: saved, synonyms: synonyms)
  }

  private struct Header: Decodable { let pixShaftVersion: Int? }
  private struct TransferEnvelope: Decodable { let transferRecords: AndroidTransferRecords? }

  private struct Native: Codable {
    let pixShaftVersion: Int
    let preferences: Preferences?
    let contentFilter: ContentFilter?
    let pinnedArtists: [PinnedArtist]?
    let searches: [String: [RememberedSearch]]?
    let history: [HistoryEntry]?
    let savedCollections: [ShaftSavedCollection]?

    let readLater: ShaftReadLaterBackup?
    let synonyms: Data?

    init(_ backup: ShaftBackup) throws {
      pixShaftVersion = 1
      preferences = backup.preferences
      contentFilter = backup.contentFilter
      pinnedArtists = backup.pinnedArtists
      searches = backup.searches
      history = backup.history
      savedCollections = backup.savedCollections
      readLater = backup.readLater
      synonyms = try backup.synonyms?.encoded()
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

  private struct AndroidSettingsBackup: Decodable {
    let settings: Settings?

    struct Settings: Decodable {
      let themeType: String?
      let saveViewHistory: Bool?
      let deleteAIIllust: Bool?
      let tabletLayout: Bool?
      let illustListLayout: Int?
      let lineCount: Int?

      var preferences: Preferences? {
        let legacyThemes = ["DEFAULT_MODE": "跟随系统", "LIGHT_MODE": "浅色", "DARK_MODE": "深色"]
        let appearance = themeType.flatMap { legacyThemes[$0] }
        let layouts: [Int: GalleryLayout] = [0: .masonry, 1: .grid, 2: .justified, 3: .single]
        let layout = illustListLayout.flatMap { layouts[$0]?.rawValue }
        let columns = lineCount.flatMap { (2...4).contains($0) ? $0 : nil }
        let ai: ContentFilter.AIVisibility? = deleteAIIllust.map { $0 ? .exclude : .all }
        guard appearance != nil || saveViewHistory != nil || layout != nil || columns != nil
          || tabletLayout != nil || ai != nil else { return nil }
        return Preferences(
          appearance: appearance, tabletTwoPane: tabletLayout, recordHistory: saveViewHistory,
          galleryLayout: layout, galleryColumns: columns, aiVisibility: ai)
      }
    }
  }
}
