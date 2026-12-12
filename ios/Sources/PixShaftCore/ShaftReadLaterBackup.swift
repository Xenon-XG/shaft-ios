import Foundation

/// Artwork and novel IDs occupy separate namespaces in both versions of Shaft.
public struct ShaftReadLaterBackup: Codable, Sendable {
  public let artworks: [Artwork]
  public let novels: [Novel]
  public var count: Int { artworks.count + novels.count }

  public init?(artworks: [Artwork], novels: [Novel]) {
    var artworkIDs = Set<Int64>()
    var novelIDs = Set<Int64>()
    self.artworks = artworks.filter { item in
      item.id > 0 && !item.title.isEmpty && item.pageCount > 0 &&
        item.thumbnail?.pixivDisplayImage == item.thumbnail &&
        item.uncroppedThumbnail?.pixivDisplayImage == item.uncroppedThumbnail &&
        item.pages.allSatisfy { $0.image.pixivImage != nil && $0.original?.pixivImage == $0.original } &&
        artworkIDs.insert(item.id).inserted
    }
    self.novels = novels.filter { item in
      item.id > 0 && !item.title.isEmpty && item.cover?.pixivDisplayImage == item.cover &&
        novelIDs.insert(item.id).inserted
    }
    guard count > 0 else { return nil }
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    guard let records = try Self(
      artworks: values.decode([Artwork].self, forKey: .artworks),
      novels: values.decode([Novel].self, forKey: .novels)
    ) else { throw ShaftBackupError.invalidBackup }
    self = records
  }
}

/// Android writes these rows inside transferRecords in its device-transfer archive.
struct AndroidTransferRecords: Decodable {
  private struct Row: Decodable {
    let id: Int64
    let json: String?
    let recordType: Int
    let updatedTime: Int64?
  }

  private let records: [Row]
  let synonyms: String?

  func merge(history: inout [HistoryEntry]?, filter: inout ContentFilter?) -> ShaftReadLaterBackup? {
    let decoder = JSONDecoder()
    var artworks = [Artwork]()
    var novels = [Novel]()
    var blocks = ContentFilter()
    var visits = [HistoryEntry]()
    for row in records.sorted(by: { ($0.updatedTime ?? 0) > ($1.updatedTime ?? 0) }) where row.id > 0 {
      switch row.recordType {
      case 1, 2, 3:
        let kind: HistoryEntry.Kind = row.recordType == 3 ? .artist : row.recordType == 2 ? .novel : .artwork
        visits.append(HistoryEntry.androidPreview(
          kind: kind, id: row.id, time: Double(row.updatedTime ?? 0), json: row.json))
      case 4: blocks.artworks.insert(row.id)
      case 5: blocks.novels.insert(row.id)
      case 6: blocks.artists.insert(row.id)
      case 7:
        if let json = row.json, let work = try? decoder.decode(AppArtwork.self, from: Data(json.utf8)),
          work.id == row.id, let artwork = work.artwork {
          artworks.append(artwork)
        }
      case 8:
        if let json = row.json, let work = try? decoder.decode(AppNovel.self, from: Data(json.utf8)),
          work.id == row.id, let novel = work.novel {
          novels.append(novel)
        }
      default: continue
      }
    }
    if !visits.isEmpty { history = BrowsingHistory.merge(history ?? [], with: visits) }
    if blocks != ContentFilter() {
      var merged = filter ?? ContentFilter()
      merged.mergeBlocklist(blocks)
      filter = merged
    }
    return ShaftReadLaterBackup(artworks: artworks, novels: novels)
  }
}
