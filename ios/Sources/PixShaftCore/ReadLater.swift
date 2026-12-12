import Foundation

public protocol ReadLaterWork: Identifiable where ID == Int64 {
  var title: String { get }
  var creator: String { get }
  var tags: [String] { get }
  var tagTranslations: [String: [String]]? { get }
  var series: WorkSeries? { get }
}

extension Artwork: ReadLaterWork {}
extension Novel: ReadLaterWork {}

public enum ReadLaterOrder: String, CaseIterable {
  case newest, oldest, title, creator

  public func results<Work: ReadLaterWork>(in works: [Work], query: String) -> [Work] {
    let terms = query.split(whereSeparator: \.isWhitespace).map(String.init)
    let matches = terms.isEmpty ? works : works.filter { work in
      terms.allSatisfy { term in
        work.title.localizedStandardContains(term) || work.creator.localizedStandardContains(term)
          || String(work.id).contains(term) || work.series?.title.localizedStandardContains(term) == true
          || work.tags.contains { $0.localizedStandardContains(term) }
          || work.tagTranslations?.values.contains { translations in
            translations.contains { $0.localizedStandardContains(term) }
          } == true
      }
    }
    switch self {
    case .newest: return matches
    case .oldest: return matches.reversed()
    case .title: return matches.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    case .creator: return matches.sorted { $0.creator.localizedStandardCompare($1.creator) == .orderedAscending }
    }
  }
}

public struct ReadLaterLibrary {
  // Keep the original array format so existing saved artworks survive an upgrade.
  private static let artworkKey = "readLater.v1"
  private static let novelKey = "readLaterNovels.v1"
  private let defaults: UserDefaults
  public private(set) var artworks: [Artwork] = []
  public private(set) var novels: [Novel] = []
  public private(set) var unreadable: Set<BookmarkContent> = []

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    if let data = defaults.data(forKey: Self.artworkKey) {
      do { artworks = try JSONDecoder().decode([Artwork].self, from: data) }
      catch { unreadable.insert(.artwork) }
    }
    if let data = defaults.data(forKey: Self.novelKey) {
      do { novels = try JSONDecoder().decode([Novel].self, from: data) }
      catch { unreadable.insert(.novel) }
    }
  }

  public mutating func toggle(_ artwork: Artwork) throws {
    try replace(artworks: toggling(artwork, in: artworks))
  }

  public mutating func toggle(_ novel: Novel) throws {
    try replace(novels: toggling(novel, in: novels))
  }

  public mutating func remove(_ ids: Set<Int64>, from content: BookmarkContent) throws {
    switch content {
    case .artwork: try replace(artworks: artworks.filter { !ids.contains($0.id) })
    case .novel: try replace(novels: novels.filter { !ids.contains($0.id) })
    }
  }

  public mutating func merge(artworks incomingArtworks: [Artwork], novels incomingNovels: [Novel]) throws {
    try replace(
      artworks: merging(incomingArtworks, into: artworks),
      novels: merging(incomingNovels, into: novels))
  }

  private func merging<Work: ReadLaterWork>(_ incoming: [Work], into stored: [Work]) -> [Work]? {
    guard !incoming.isEmpty else { return nil }
    var ids = Set(stored.map(\.id))
    let additions = incoming.filter { $0.id > 0 && ids.insert($0.id).inserted }
    return additions.isEmpty ? nil : stored + additions
  }

  private func toggling<Work: ReadLaterWork>(_ item: Work, in stored: [Work]) -> [Work] {
    if stored.contains(where: { $0.id == item.id }) { return stored.filter { $0.id != item.id } }
    return [item] + stored
  }

  private mutating func replace(artworks: [Artwork]? = nil, novels: [Novel]? = nil) throws {
    guard !(artworks != nil && unreadable.contains(.artwork)),
          !(novels != nil && unreadable.contains(.novel))
    else { throw CocoaError(.fileReadCorruptFile) }
    // Finish both encodes before changing either persisted list during a backup merge.
    let encoder = JSONEncoder()
    let artworkData = try artworks.map { try encoder.encode($0) }
    let novelData = try novels.map { try encoder.encode($0) }
    if let artworks, let artworkData {
      defaults.set(artworkData, forKey: Self.artworkKey)
      self.artworks = artworks
    }
    if let novels, let novelData {
      defaults.set(novelData, forKey: Self.novelKey)
      self.novels = novels
    }
  }
}
