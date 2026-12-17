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
  // The authorized Home feed and its refresh indicator have the same
  // lifetime, including an in-flight read when the privacy lock remounts.
  @ObservationIgnored let homeInteraction = HomeTabInteraction()
  @ObservationIgnored private var protectsSnapshot = false
  @ObservationIgnored private(set) var readingSnapshot = false
  @ObservationIgnored private(set) var deferredHomeChange = false
  @ObservationIgnored private(set) var snapshotReadFailed = false

  func inspectSnapshot() {
    guard protectsSnapshot, !readingSnapshot, isLoading, !items.isEmpty else { return }
    readingSnapshot = true
    #if DEBUG && targetEnvironment(simulator)
    GalleryMotionFixture.note("readingCache", id: Int64(items.count))
    #endif
  }

  private func clearSnapshotIntent() {
    protectsSnapshot = false
    readingSnapshot = false
    deferredHomeChange = false
    snapshotReadFailed = false
  }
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
  private struct LoadIdentity: Equatable {
    let feed: Source
    let session: UUID
    let content: Int
  }
  @ObservationIgnored private var retainedLoad: (LoadIdentity, UUID, Task<Void, Never>)?

  typealias Loader = @MainActor (Source, PageCursor?, PixivAccess?) async throws -> FeedBatch<Item>

  typealias SnapshotReader = @MainActor () async -> [Item]

  func isCurrent(_ feed: Source, session: UUID, contentRevision: Int) -> Bool {
    currentFeed == feed && currentSession == session && currentContentRevision == contentRevision
  }

  func discardIfScopeChanged(session: UUID, contentRevision: Int) {
    guard let currentSession,
          currentSession != session || currentContentRevision != contentRevision else { return }
    // A new scoped task may already be queued but not yet have entered the
    // actor. Let it clear the old data instead of cancelling the new request.
    if let replacement = retainedLoad?.0,
       replacement.session == session, replacement.content == contentRevision { return }
    discard()
  }

  func discard() {
    clearSnapshotIntent()
    homeInteraction.reset()
    retainedLoad?.2.cancel()
    retainedLoad = nil
    resetRelated()
    requestID = UUID()
    currentFeed = nil
    currentSession = nil
    currentContentRevision = nil
    items = []
    cursor = nil
    error = nil
    pagingError = nil
    isLoading = false
    isLoadingMore = false
    pageAddedItems = false
    seenCursors.removeAll()
    arrivals = ArtworkArrivalQueue()
    hasFirstPage = false
  }

  func load(
    _ feed: Source, session: SessionStore, contentRevision: Int, snapshot: SnapshotReader?,
    usesAccount: Bool, automatic: Bool = false, keepOnRemount: Bool = false, using loader: @escaping Loader
  ) async {
    guard keepOnRemount else {
      await loadFirstPage(
        feed, session: session, contentRevision: contentRevision, snapshot: snapshot,
        usesAccount: usesAccount, automatic: automatic, using: loader)
      return
    }

    let scope = LoadIdentity(feed: feed, session: session.revision, content: contentRevision)
    if automatic, let running = retainedLoad, running.0 == scope {
      await running.2.value
      return
    }
    if automatic, hasFirstPage, isCurrent(feed, session: scope.session, contentRevision: scope.content) { return }
    retainedLoad?.2.cancel()
    let id = UUID()
    // The built-in privacy lock removes the root views. An already authorized
    // Home read can finish without a second HTTP request after unlock. Keep the
    // task, not the protected view, in memory. Explicit refresh still reloads.
    let task = Task { @MainActor [weak self, weak session] in
      guard let self, let session, session.revision == scope.session else { return }
      await self.loadFirstPage(
        feed, session: session, contentRevision: contentRevision, snapshot: snapshot,
        usesAccount: usesAccount, automatic: false, protectCached: automatic, using: loader)
    }
    retainedLoad = (scope, id, task)
    await task.value
    if retainedLoad?.1 == id { retainedLoad = nil }
  }

  private func loadFirstPage(
    _ feed: Source, session: SessionStore, contentRevision: Int, snapshot: SnapshotReader?,
    usesAccount: Bool, automatic: Bool, protectCached: Bool = false, using loader: Loader
  ) async {
    let revision = session.revision
    guard !Task.isCancelled else { return }
    if !isCurrent(feed, session: revision, contentRevision: contentRevision) {
      if currentSession != nil { homeInteraction.reset() }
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
    clearSnapshotIntent()
    isLoading = true
    isLoadingMore = false
    error = nil
    pagingError = nil
    defer { if requestID == id { isLoading = false } }

    if items.isEmpty, let snapshot {
      let cached = await snapshot()
      guard requestID == id, session.revision == revision, !Task.isCancelled else { return }
      // This is the last usable frame, not a new result. Only freshly
      // returned images may enter; a warm launch can never play two waves.
      protectsSnapshot = protectCached && !cached.isEmpty
      items = cached
    }

    do {
      let batch = try await fetch(session: session, usesAccount: usesAccount) { access in
        try await loader(feed, nil, access)
      }
      try Task.checkCancellation()
      guard requestID == id, session.revision == revision else { return }
      // A touch-down or a scroll on a cached work owns this page. It is
      // never replaced under a finger, behind detail, on return, or by an
      // idle timer. The fresh disk snapshot is already saved; an explicit
      // pull or double-tap still makes one real fresh request.
      if protectsSnapshot && readingSnapshot {
        deferredHomeChange = items.map(\.id) != batch.items.map(\.id)
        // Only this exact ordered page in the current session owns the
        // server cursor. Keep every card and scroll position in place.
        if !deferredHomeChange {
          seenCursors.removeAll()
          pageAddedItems = !items.isEmpty
          cursor = batch.next
        }
        homeInteraction.covers.discard()
        hasFirstPage = true
        #if DEBUG && targetEnvironment(simulator)
        GalleryMotionFixture.note("keptCache", id: Int64(items.count))
        #endif
        return
      }
      seenCursors.removeAll()
      merge(batch, replacing: true)
      hasFirstPage = true
    } catch {
      guard requestID == id, session.revision == revision, !Task.isCancelled else { return }
      if protectsSnapshot {
        // No failed-refresh banner pushing the cached grid down, and no
        // blind reload after unlock. The centered failure notice can retry
        // through the ordinary, explicit refresh controls.
        hasFirstPage = true
        snapshotReadFailed = true
        #if DEBUG && targetEnvironment(simulator)
        GalleryMotionFixture.note("keptOnFailure", id: Int64(items.count))
        #endif
        return
      }
      self.error = error.localizedDescription
      #if DEBUG && targetEnvironment(simulator)
      recordHomeList()
      #endif
    }
  }

  func loadMore(
    _ feed: Source, session: SessionStore, usesAccount: Bool,
    beforeAppend: @MainActor ([Item]) -> Void = { _ in }, using loader: Loader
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
      merge(batch, replacing: false, beforeAppend: beforeAppend)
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

  private func merge(_ batch: FeedBatch<Item>, replacing: Bool,
                     beforeAppend: @MainActor ([Item]) -> Void = { _ in }) {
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
      beforeAppend(newItems)
      items.append(contentsOf: newItems)
    }
    cursor = batch.next.flatMap { seenCursors.contains($0) ? nil : $0 }
    #if DEBUG && targetEnvironment(simulator)
    recordHomeList()
    #endif
  }
}
