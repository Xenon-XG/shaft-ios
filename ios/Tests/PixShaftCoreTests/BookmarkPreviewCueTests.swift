import Foundation
import Testing
@testable import PixShaftCore

@Test func onlyTheRecentConfirmedHomeBookmarkCanShowSuggestions() throws {
  let session = UUID()
  let start = Date(timeIntervalSince1970: 10_000)
  let change = PendingChange(kind: .artworkBookmark, targetID: 1, enabled: true)
  let unstar = PendingChange(kind: .artworkBookmark, targetID: 1, enabled: false)
  let other = PendingChange(kind: .novelBookmark, targetID: 1, enabled: true)
  let cue = try #require(BookmarkPreviewCue(change, session: session, now: start))
  #expect(BookmarkPreviewCue(unstar, session: session) == nil)
  #expect(BookmarkPreviewCue(other, session: session) == nil)
  #expect(!cue.accepts(confirmation: nil, session: session, pending: change, now: start))
  #expect(!cue.accepts(confirmation: other.id, session: session, pending: nil, now: start))
  #expect(!cue.accepts(confirmation: change.id, session: UUID(), pending: nil, now: start))
  #expect(!cue.accepts(confirmation: change.id, session: session, pending: unstar, now: start))
  #expect(!cue.accepts(confirmation: change.id, session: session, pending: nil, now: start.addingTimeInterval(8)))
  #expect(cue.accepts(confirmation: change.id, session: session, pending: change, now: start))
  #expect(cue.accepts(confirmation: change.id, session: session, pending: nil, now: start.addingTimeInterval(2)))
}

@Test func relatedArtworkSuggestionsPreserveFilteringAndOrder() throws {
  let change = PendingChange(kind: .artworkBookmark, targetID: 1, enabled: true)
  let cue = try #require(BookmarkPreviewCue(change, session: UUID()))
  var filter = ContentFilter()
  filter.artworks = [3]
  filter.blockTag("hidden")
  filter.aiVisibility = .exclude
  func work(_ id: Int64) -> Artwork {
    Artwork(id: id, title: "", creator: "", thumbnail: URL(string: "https://example.invalid/art"),
            pages: [], pageCount: 1, caption: "", tags: id == 4 ? ["Hidden"] : [],
            isBookmarked: id == 6, kind: .illustration, creatorID: 102, series: nil, isAI: id == 5)
  }
  let page = [1, 2, 2, 3, 4, 5, 6, 7, 8, 9].map { work(Int64($0)) }
  #expect(cue.candidates(in: page, filter: filter).map(\.id) == [2, 7, 8])
}

@MainActor @Test func coverBatchPreservesOrderAndPublishesOnce() async throws {
  let change = PendingChange(kind: .artworkBookmark, targetID: 1, enabled: true)
  let ticket = try #require(BookmarkPreviewCue(change, session: UUID()))
  var rows: [[Int]] = []
  await ticket.collectCovers(count: 3) { index -> Int? in
    try? await Task.sleep(for: .milliseconds([90, 10, 30][index]))
    return index + 25
  } present: { rows.append($0) }
  #expect(rows == [[25, 26, 27]])
}

@MainActor @Test func readyImageAppearsWhileAnotherRequestStalls() async throws {
  let session = UUID()
  let change = PendingChange(kind: .artworkBookmark, targetID: 1, enabled: true)
  let ticket = try #require(BookmarkPreviewCue(change, session: session))
  var rows: [[Int]] = []
  let start = ContinuousClock.now
  await ticket.collectCovers(count: 2) { index -> Int? in
    do {
      try await Task.sleep(for: index == 0 ? .milliseconds(900) : .seconds(9))
      return index + 25
    } catch { return nil }
  } present: { ready in
    #expect(ticket.accepts(confirmation: change.id, session: session, pending: nil))
    rows.append(ready)
  }
  #expect(rows == [[25]])
  #expect(start.duration(to: .now) < .seconds(8))
}

@MainActor @Test func allFailedThumbnailsDoNotOpenAnEmptyShelf() async throws {
  let change = PendingChange(kind: .artworkBookmark, targetID: 1, enabled: true)
  let ticket = try #require(BookmarkPreviewCue(change, session: UUID()))
  var rows: [[Int]] = []
  await ticket.collectCovers(count: 3) { _ -> Int? in nil } present: { rows.append($0) }
  #expect(rows.isEmpty)
}
