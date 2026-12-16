import Foundation
import Observation
import PixShaftCore

@MainActor
@Observable
final class FeedModel<Source: Hashable, Item: Identifiable & Sendable> {
  private(set) var items: [Item] = []
  private(set) var arrivals = ArtworkArrivalQueue()
  private var hasFirstPage = false
  private(set) var cursor: PageCursor?
  private(set) var isLoading = false
  private(set) var isLoadingMore = false
  private(set) var pageAddedItems = false
  private(set) var error: String?
  private(set) var pagingError: String?

  private var requestID = UUID()
  private var currentFeed: Source?
  private var currentSession: UUID?
  private var currentContentRevision: Int?
  private var seenCursors = Set<PageCursor>()

  typealias Loader = @MainActor (Source, PageCursor?, PixivAccess?) async throws -> FeedBatch<Item>

  typealias SnapshotReader = @MainActor () async -> [Item]

  func load(
    _ feed: Source, session: SessionStore, contentRevision: Int, snapshot: SnapshotReader?,
    usesAccount: Bool, automatic: Bool = false, using loader: Loader
  ) async {
    let revision = session.revision
    if currentFeed != feed || currentSession != revision
      || currentContentRevision != contentRevision
    {
      items = []
      cursor = nil
      seenCursors.removeAll()
      arrivals = ArtworkArrivalQueue()
      hasFirstPage = false
    } else if automatic, Item.self == Artwork.self, hasFirstPage, !items.isEmpty {
      // A tab or detail round trip must not replace a scrolled, paginated feed.
      return
    }
    currentFeed = feed
    currentSession = revision
    currentContentRevision = contentRevision
    let id = UUID()
    requestID = id
    isLoading = true
    isLoadingMore = false
    error = nil
    pagingError = nil
    defer { if requestID == id { isLoading = false } }

    if items.isEmpty, let snapshot {
      let cached = await snapshot()
      guard requestID == id, session.revision == revision, !Task.isCancelled else { return }
      if let cards = cached as? [Artwork] {
        arrivals.stage(cards.map(\.id), existing: [], batch: .initial)
      }
      items = cached
    }

    do {
      let batch = try await fetch(session: session, usesAccount: usesAccount) { access in
        try await loader(feed, nil, access)
      }
      try Task.checkCancellation()
      guard requestID == id, session.revision == revision else { return }
      seenCursors.removeAll()
      merge(batch, replacing: true)
      hasFirstPage = true
    } catch {
      guard requestID == id, session.revision == revision, !Task.isCancelled else { return }
      self.error = error.localizedDescription
    }
  }

  func loadMore(
    _ feed: Source, session: SessionStore, usesAccount: Bool, using loader: Loader
  ) async {
    guard !isLoading, !isLoadingMore, let cursor, let revision = currentSession,
      currentFeed == feed, revision == session.revision
    else { return }
    let id = requestID
    isLoadingMore = true
    pagingError = nil
    defer { if requestID == id { isLoadingMore = false } }

    do {
      let batch = try await fetch(session: session, usesAccount: usesAccount) { access in
        try await loader(feed, cursor, access)
      }
      try Task.checkCancellation()
      guard requestID == id, session.revision == revision else { return }
      seenCursors.insert(cursor)
      merge(batch, replacing: false)
    } catch {
      guard requestID == id, session.revision == revision, !Task.isCancelled else { return }
      pagingError = error.localizedDescription
    }
  }

  private func fetch(
    session: SessionStore, usesAccount: Bool,
    _ operation: (PixivAccess?) async throws -> FeedBatch<Item>
  ) async throws -> FeedBatch<Item> {
    if usesAccount { return try await session.request(operation) }
    return try await operation(nil)
  }

  private func merge(_ batch: FeedBatch<Item>, replacing: Bool) {
    let previous = Set(items.map(\.id))
    var ids = replacing ? Set<Item.ID>() : previous
    let newItems = batch.items.filter { ids.insert($0.id).inserted }
    pageAddedItems = !newItems.isEmpty
    if let cards = newItems as? [Artwork] {
      let existing = Set(previous.compactMap { $0 as? Int64 })
      arrivals.stage(cards.map(\.id), existing: existing,
                     batch: replacing ? (items.isEmpty ? .initial : .refresh) : .nextPage)
    }
    if replacing {
      items = newItems
    } else {
      items.append(contentsOf: newItems)
    }
    cursor = batch.next.flatMap { seenCursors.contains($0) ? nil : $0 }
  }
}
