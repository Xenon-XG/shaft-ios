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
