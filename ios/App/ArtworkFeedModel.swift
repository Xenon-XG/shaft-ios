import Foundation
import Observation
import PixShaftCore

@MainActor
@Observable
final class ArtworkFeedModel {
  private(set) var artworks: [Artwork] = []
  private(set) var cursor: PageCursor?
  private(set) var isLoading = false
  private(set) var isLoadingMore = false
  private(set) var error: String?
  private(set) var pagingError: String?

  private var requestID = UUID()
  private var currentFeed: ArtworkFeed?
  private var currentSession: UUID?
  private var seenCursors = Set<PageCursor>()

  func load(_ feed: ArtworkFeed, session: SessionStore) async {
    let revision = session.revision
    if currentFeed != feed || currentSession != revision {
      artworks = []
    }
    currentFeed = feed
    currentSession = revision
    let id = UUID()
    requestID = id
    isLoading = true
    isLoadingMore = false
    error = nil
    pagingError = nil
    cursor = nil
    seenCursors.removeAll()
    defer { if requestID == id { isLoading = false } }

    do {
      let batch = try await session.request { access in
        try await session.client.feed(feed, access: access)
      }
      try Task.checkCancellation()
      guard requestID == id, session.revision == revision else { return }
      merge(batch, replacing: true)
    } catch {
      guard requestID == id, session.revision == revision, !Task.isCancelled else { return }
      self.error = error.localizedDescription
    }
  }

  func loadMore(_ feed: ArtworkFeed, session: SessionStore) async {
    guard !isLoading, !isLoadingMore, let cursor, let revision = currentSession,
      currentFeed == feed, revision == session.revision
    else { return }
    let id = requestID
    isLoadingMore = true
    pagingError = nil
    defer { if requestID == id { isLoadingMore = false } }

    do {
      let batch = try await session.request { access in
        try await session.client.feed(feed, cursor: cursor, access: access)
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

  private func merge(_ batch: ArtworkBatch, replacing: Bool) {
    if replacing { artworks = [] }
    var ids = Set(artworks.map(\.id))
    artworks.append(contentsOf: batch.artworks.filter { ids.insert($0.id).inserted })
    cursor = batch.next.flatMap { seenCursors.contains($0) ? nil : $0 }
  }
}
