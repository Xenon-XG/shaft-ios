import Foundation

public struct ContentFilter: Equatable, Codable, Sendable {
  public enum AIVisibility: String, CaseIterable, Codable, Sendable {
    case all, exclude, only
  }

  public var aiVisibility: AIVisibility = .all
  public var artists: Set<Int64> = []
  public var artworks: Set<Int64> = []
  public var novels: Set<Int64> = []
  public private(set) var tags: Set<String> = []

  public init() {}

  public func encode(to encoder: any Encoder) throws {
    var fields = encoder.container(keyedBy: CodingKeys.self)
    try fields.encode(aiVisibility, forKey: .aiVisibility)
    try fields.encode(artists.sorted(), forKey: .artists)
    try fields.encode(artworks.sorted(), forKey: .artworks)
    try fields.encode(novels.sorted(), forKey: .novels)
    try fields.encode(tags.sorted(), forKey: .tags)
  }

  private enum CodingKeys: String, CodingKey { case aiVisibility, artists, artworks, novels, tags }

  public mutating func blockTag(_ tag: String) {
    let value = Self.normalized(tag)
    if !value.isEmpty { tags.insert(value) }
  }

  public mutating func unblockTag(_ tag: String) {
    tags.remove(Self.normalized(tag))
  }

  public mutating func mergeBlocklist(_ other: ContentFilter) {
    artworks.formUnion(other.artworks.filter { $0 > 0 })
    novels.formUnion(other.novels.filter { $0 > 0 })
    artists.formUnion(other.artists.filter { $0 > 0 })
    for tag in other.tags { blockTag(tag) }
  }

  public func allows(_ artwork: Artwork) -> Bool {
    !artworks.contains(artwork.id)
      && allows(creatorID: artwork.creatorID, tags: artwork.tags, isAI: artwork.isAI)
  }

  public func allows(_ novel: Novel) -> Bool {
    !novels.contains(novel.id)
      && allows(creatorID: novel.creatorID, tags: novel.tags, isAI: novel.isAI)
  }

  private func allows(creatorID: Int64?, tags itemTags: [String], isAI: Bool?) -> Bool {
    if let creatorID, artists.contains(creatorID) { return false }
    if !tags.isEmpty && itemTags.contains(where: { tags.contains(Self.normalized($0)) }) {
      return false
    }
    switch aiVisibility {
    case .all: return true
    case .exclude: return isAI != true
    case .only: return isAI == true
    }
  }

  private static func normalized(_ tag: String) -> String {
    tag.trimmingCharacters(in: .whitespacesAndNewlines)
      .precomposedStringWithCanonicalMapping
      .lowercased()
  }
}
