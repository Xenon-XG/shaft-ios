import Foundation

/// Only a fresh heart tap in the visible recommendations feed may suggest more
/// work. Completing some other queued mutation (even for the same ID) cannot.
public struct BookmarkPreviewCue: Equatable, Sendable {
  public let changeID: UUID
  public let artworkID: Int64
  private let session: UUID
  private let startedAt: Date
  private static let lifetime: TimeInterval = 8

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
    guard confirmation == changeID, session == self.session, (0..<Self.lifetime).contains(age) else {
      return false
    }
    // The successful write can remain in the in-memory queue until its next
    // rescan. A newer intent, failure, or removal always suppresses the shelf.
    return pending == nil || (pending?.id == changeID && pending?.failure == nil)
  }

  private enum Event<Value: Sendable>: Sendable {
    case finished(Int, Value?)
    case flush
  }

  /// Fetch the filtered set in parallel. Publish once, in source order, when
  /// all finish or shortly after the first success. Never hold a ready image
  /// behind a stalled neighbour, or slide new targets underneath a user's tap.
  @MainActor
  public func collectCovers<Value: Sendable>(
    count: Int, fetch: @escaping @MainActor @Sendable (Int) async -> Value?,
    present: @MainActor ([Value]) -> Void
  ) async {
    let age = Date.now.timeIntervalSince(startedAt)
    guard (1...3).contains(count), (0..<Self.lifetime).contains(age), !Task.isCancelled else { return }
    let budget = max(0.01, Self.lifetime - age - 0.08)
    await withTaskGroup(of: Event<Value>.self) { group in
      defer { group.cancelAll() }
      group.addTask {
        try? await Task.sleep(for: .seconds(budget))
        return .flush
      }
      for index in 0..<count {
        group.addTask {
          guard !Task.isCancelled else { return .flush }
          return .finished(index, await fetch(index))
        }
      }

      var finished = 0
      var ready: [Int: Value] = [:]
      for await event in group {
        guard !Task.isCancelled else { return }
        if case .finished(let index, let image) = event {
          finished += 1
          if let image {
            if ready.isEmpty && finished < count {
              group.addTask {
                try? await Task.sleep(for: .milliseconds(260))
                return .flush
              }
            }
            ready[index] = image
          }
          if finished < count { continue }
        }
        guard !ready.isEmpty, Date.now.timeIntervalSince(startedAt) < Self.lifetime else { return }
        // Display before leaving the group: an uncooperative download should
        // not keep the UI waiting while its cancellation completes.
        present((0..<count).compactMap { ready[$0] })
        return
      }
    }
  }

  public func candidates(in works: [Artwork], filter: ContentFilter) -> [Artwork] {
    var seen: Set<Int64> = [artworkID]
    return Array(works.filter {
      $0.id > 0 && $0.thumbnail != nil && !$0.isBookmarked && filter.allows($0)
        && seen.insert($0.id).inserted
    }.prefix(3))
  }
}
