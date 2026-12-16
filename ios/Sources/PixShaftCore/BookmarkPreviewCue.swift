import Foundation

/// Only a fresh heart tap in the visible recommendations feed may suggest more
/// work. Completing some other queued mutation (even for the same ID) cannot.
public struct BookmarkPreviewCue: Equatable, Sendable {
  public let changeID: UUID
  public let artworkID: Int64
  private let session: UUID
  private let startedAt: Date

  public init?(_ change: PendingChange, session: UUID, now: Date = .now) {
    guard change.kind == .artworkBookmark, change.enabled,
      change.targetID > 0, change.failure == nil else { return nil }
    changeID = change.id
    artworkID = change.targetID
    self.session = session
    startedAt = now
  }

  public func accepts(confirmation: UUID?, session: UUID, pending: PendingChange?,
                      now: Date = .now) -> Bool {
    let age = now.timeIntervalSince(startedAt)
    guard confirmation == changeID, session == self.session, (0..<8).contains(age) else {
      return false
    }
    // The successful write can remain in the in-memory queue until its next
    // rescan. A newer intent, failure, or removal always suppresses the shelf.
    return pending == nil || (pending?.id == changeID && pending?.failure == nil)
  }

  public func candidates(in works: [Artwork], filter: ContentFilter) -> [Artwork] {
    var seen: Set<Int64> = [artworkID]
    return Array(works.filter {
      $0.id > 0 && $0.thumbnail != nil && !$0.isBookmarked && filter.allows($0)
        && seen.insert($0.id).inserted
    }.prefix(3))
  }
}
