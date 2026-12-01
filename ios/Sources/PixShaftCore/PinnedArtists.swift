import Foundation

public struct PinnedArtist: Codable, Equatable, Identifiable, Sendable {
  public let id: Int64
  public let name: String
  public let handle: String?
  public let avatar: URL?
  fileprivate let updatedTime: Int64

  public init(_ artist: Artist) {
    self.init(artist, updatedTime: Int64(Date.now.timeIntervalSince1970 * 1_000))
  }

  fileprivate init(_ artist: Artist, updatedTime: Int64) {
    id = artist.id
    name = artist.name
    handle = artist.handle
    avatar = artist.avatar?.pixivDisplayImage
    self.updatedTime = updatedTime
  }
}

public enum PinnedArtistsBackup {
  private struct Payload: Codable {
    struct Entry: Codable {
      let id: Int64
      let json: String
      let entityType: Int
      let recordType: Int
      let updatedTime: Int64
    }

    let pinnedUserEntityList: [Entry]
  }

  private struct PublicProfile: Encodable {
    let id: Int64
    let name: String
    let account: String?
    let profile_image_urls: [String: URL]?
  }

  public static func export(_ artists: [PinnedArtist]) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let entries = try artists.map { artist in
      let profile = PublicProfile(
        id: artist.id, name: artist.name, account: artist.handle,
        profile_image_urls: artist.avatar.map { ["medium": $0] })
      let json = String(decoding: try encoder.encode(profile), as: UTF8.self)
      return Payload.Entry(
        id: artist.id, json: json, entityType: 2, recordType: 9, updatedTime: artist.updatedTime)
    }
    return try encoder.encode(Payload(pinnedUserEntityList: entries))
  }

  public static func restore(_ data: Data, into artists: [PinnedArtist]) throws -> [PinnedArtist] {
    let decoder = JSONDecoder()
    let payload = try decoder.decode(Payload.self, from: data)
    let imported = payload.pinnedUserEntityList.compactMap { entry -> PinnedArtist? in
      guard entry.entityType == 2, entry.recordType == 9,
        let artist = try? decoder.decode(AppArtist.self, from: Data(entry.json.utf8)).artist,
        artist.id == entry.id
      else { return nil }
      return PinnedArtist(artist, updatedTime: entry.updatedTime)
    }
    return merge(artists, with: imported)
  }

  public static func merge(_ artists: [PinnedArtist], with imported: [PinnedArtist]) -> [PinnedArtist] {
    var merged: [Int64: PinnedArtist] = [:]
    for artist in artists + imported where artist.id > 0 && !artist.name.isEmpty {
      if let current = merged[artist.id], current.updatedTime >= artist.updatedTime { continue }
      merged[artist.id] = artist
    }
    return merged.values.sorted {
      if $0.updatedTime != $1.updatedTime { return $0.updatedTime > $1.updatedTime }
      return $0.id < $1.id
    }
  }
}
