import Foundation

/// A request belongs to one successful, local bookmark and one incarnation
/// of the home feed. It is not a presentation token or a visibility timer.
public struct RelatedArtworkInsertion: Sendable {
  public let sourceID: Int64
  public let changeID: UUID
  public let generation: UUID
  public let session: UUID

  public init?(_ change: PendingChange, generation: UUID, session: UUID) {
    guard change.kind == .artworkBookmark, change.enabled, change.failure == nil,
          change.targetID > 0 else { return nil }
    sourceID = change.targetID
    changeID = change.id
    self.generation = generation
    self.session = session
  }

  /// Resolve the current index, not the one captured before an async response.
  /// Match Shaft v4.9.14 RecmdIllustFeedFragment: take the first five
  /// before filtering, then splice the survivors right after the source.
  /// Return ordinary artworks, in server order, not a temporary preview block.
  public func plan(
    after current: [Int64], from recommendations: [Artwork], filter: ContentFilter,
    generation: UUID, session: UUID
  ) -> (index: Int, items: [Artwork])? {
    guard self.generation == generation, self.session == session,
          let index = current.firstIndex(of: sourceID) else { return nil }
    var seen = Set(current)
    var items: [Artwork] = []
    for art in recommendations.prefix(5) where art.id > 0 && art.thumbnail != nil
      && filter.allows(art) && seen.insert(art.id).inserted {
      items.append(art)
    }
    guard !items.isEmpty else { return nil }
    return (index + 1, items)
  }
}
