import Foundation
import Observation
import PixShaftCore

@MainActor
@Observable
final class FeedModel<Source: Hashable, Item: Identifiable & Sendable> {
  private(set) var items: [Item] = []
  private(set) var arrivals = ArtworkArrivalQueue()
  private(set) var relatedIDs: Set<Int64> = []
  private(set) var generation = UUID()
  @ObservationIgnored private var waiting: [RelatedArtworkInsertion] = []
  @ObservationIgnored private var active: [UUID: Task<Void, Never>] = [:]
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
      resetRelated()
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
      #if DEBUG && targetEnvironment(simulator)
      recordHomeList()
      #endif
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

  /// The normal cards own their own image requests and enter when decoded.
  /// Insert metadata once, so one slow cover cannot hold up its neighbours.
  /// This is the actual backing list: ordinary scrolling, tab changes, detail,
  /// pure mode and later bookmark changes have no removal path.
  func requestRelated(
    _ change: PendingChange, for expected: UUID, session: SessionStore, preferences: AppPreferences
  ) {
    guard generation == expected, currentSession == session.revision, session.user != nil,
          Item.self == Artwork.self, waiting.count < 24,
          let request = RelatedArtworkInsertion(change, generation: expected, session: session.revision)
    else { return }
    waiting.append(request)
    pumpRelated(session: session, preferences: preferences)
  }

  private func pumpRelated(session: SessionStore, preferences: AppPreferences) {
    while active.count < 3, !waiting.isEmpty {
      let ticket = waiting.removeFirst()
      guard ticket.generation == generation, ticket.session == session.revision else { continue }
      let filterRevision = preferences.filterRevision
      active[ticket.changeID] = Task { @MainActor [weak self] in
        defer { self?.finished(ticket.changeID, session: session, preferences: preferences) }
        do {
          let page: ArtworkBatch = try await session.request { access in
            guard let access else { throw PixivError.authenticationRequired }
            return try await session.client.feed(.related(ticket.sourceID), cursor: nil, access: access)
          }
          guard let self, !Task.isCancelled, preferences.filterRevision == filterRevision,
                let list = self.items as? [Artwork],
                let insertion = ticket.plan(
                  after: list.map(\.id), from: page.items, filter: preferences.filter,
                  generation: self.generation, session: session.revision),
                let additions = insertion.items as? [Item] else { return }
          let ids = insertion.items.map(\.id)
          self.arrivals.stage(ids, existing: Set(list.map(\.id)), batch: .related, sourceID: ticket.sourceID)
          self.relatedIDs.formUnion(ids)
          self.items.insert(contentsOf: additions, at: insertion.index)
          #if DEBUG && targetEnvironment(simulator)
          if GalleryMotionFixture.bookmark {
            GalleryMotionFixture.note("inserted", id: ticket.sourceID, x: Double(additions.count))
            self.recordHomeList()
          }
          #endif
        } catch {
          // This optional fetch never changes the result of the actual bookmark
          // and never discards existing works, including earlier insertions.
        }
      }
    }
  }

  private func finished(_ id: UUID, session: SessionStore, preferences: AppPreferences) {
    guard active.removeValue(forKey: id) != nil else { return }
    pumpRelated(session: session, preferences: preferences)
  }

  /// Called at a safety boundary, or *after* a complete first page succeeds.
  /// An in-flight pull-to-refresh or a failed one leaves the list untouched.
  private func resetRelated() {
    generation = UUID()
    for task in active.values { task.cancel() }
    active.removeAll()
    waiting.removeAll()
    relatedIDs.removeAll()
  }

  #if DEBUG && targetEnvironment(simulator)
  private func recordHomeList() {
    guard GalleryMotionFixture.bookmark, (currentFeed as? ArtworkFeed) == .recommendations,
          let list = items as? [Artwork] else { return }
    GalleryMotionFixture.note("list", id: Int64(list.count), x: Double(relatedIDs.count))
    for (index, card) in list.enumerated() {
      GalleryMotionFixture.note("row", id: card.id, x: Double(index))
    }
  }
  #endif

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
      resetRelated()
      items = newItems
    } else {
      items.append(contentsOf: newItems)
    }
    cursor = batch.next.flatMap { seenCursors.contains($0) ? nil : $0 }
    #if DEBUG && targetEnvironment(simulator)
    recordHomeList()
    #endif
  }
}
