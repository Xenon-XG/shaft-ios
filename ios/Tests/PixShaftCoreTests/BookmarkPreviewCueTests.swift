import Foundation
import Testing
@testable import PixShaftCore

private func postcard(_ id: Int64, saved: Bool = false) -> Artwork {
  Artwork(id: id, title: "Card \(id)", creator: "", thumbnail: URL(string: "https://example.invalid/art"),
          pages: [], pageCount: 1, caption: "", tags: id == 4 ? ["Hidden"] : [],
          isBookmarked: saved, kind: .illustration, creatorID: 102, series: nil, isAI: id == 5)
}

@Test func insertFiveNormalWorksAfterTheSourceAndPreserveBothBatches() throws {
  let generation = UUID(), account = UUID()
  let first = PendingChange(kind: .artworkBookmark, targetID: 1, enabled: true)
  let second = PendingChange(kind: .artworkBookmark, targetID: 25, enabled: true)
  let a = try #require(RelatedArtworkInsertion(first, generation: generation, session: account))
  let b = try #require(RelatedArtworkInsertion(second, generation: generation, session: account))
  var list: [Int64] = [1, 2, 3, 4]
  let candidates = [25, 26, 27, 28, 29, 30].map { postcard(Int64($0)) }
  let batchA = try #require(a.plan(after: list, from: candidates, filter: .init(),
                                    generation: generation, session: account))
  list.insert(contentsOf: batchA.items.map(\.id), at: batchA.index)
  #expect(list == [1, 25, 26, 27, 28, 29, 2, 3, 4])
  let neighbors = [2, 25, 31, 31, 32, 33, 34, 35, 36].map { postcard(Int64($0)) }
  let batchB = try #require(b.plan(after: list, from: neighbors, filter: .init(),
                                    generation: generation, session: account))
  list.insert(contentsOf: batchB.items.map(\.id), at: batchB.index)
  #expect(list == [1, 25, 31, 32, 26, 27, 28, 29, 2, 3, 4])
  #expect(Set(list).count == list.count)
  let cancel = PendingChange(kind: .artworkBookmark, targetID: 1, enabled: false)
  #expect(RelatedArtworkInsertion(cancel, generation: generation, session: account) == nil)
  #expect(list.contains(25) && list.contains(31))
}

@Test func currentSourcePositionAndSafetyBoundariesControlInsertion() throws {
  let generation = UUID(), account = UUID()
  let change = PendingChange(kind: .artworkBookmark, targetID: 11, enabled: true)
  let a = try #require(RelatedArtworkInsertion(change, generation: generation, session: account))
  var filter = ContentFilter()
  filter.artworks = [3]
  filter.blockTag("hidden")
  filter.aiVisibility = .exclude
  let page = [2, 3, 4, 5, 6, 7, 8].map { postcard(Int64($0)) }
  let tail = try #require(a.plan(after: [1, 2, 7, 11], from: page, filter: filter,
                                 generation: generation, session: account))
  #expect(tail.index == 4)
  #expect(tail.items.map(\.id) == [6])
  let moved = try #require(a.plan(after: [1, 9, 10, 11, 2, 7, 12], from: page, filter: filter,
                                  generation: generation, session: account))
  #expect(moved.index == 4)
  #expect(a.plan(after: [11], from: page, filter: filter, generation: UUID(), session: account) == nil)
  #expect(a.plan(after: [11], from: page, filter: filter, generation: generation, session: UUID()) == nil)
  #expect(a.plan(after: [1], from: page, filter: filter, generation: generation, session: account) == nil)
  #expect(a.plan(after: [11], from: [], filter: filter, generation: generation, session: account) == nil)
}

@MainActor @Test func relatedArrivalsNeverReplayExistingCardsOrReplacePendingOnes() {
  let ledger = ArtworkArrivalQueue()
  ledger.stage([1, 2], existing: [], batch: .initial)
  _ = ledger.take(1, visible: true, reduceMotion: false)
  ledger.stage([1, 25, 26, 27, 28, 29, 30], existing: [1, 2], batch: .related)
  #expect(!ledger.contains(1) && ledger.contains(2))
  #expect(ledger.contains(29) && !ledger.contains(30))
  #expect(ledger.take(25, visible: true, reduceMotion: true) == nil)
  #expect(!ledger.contains(25))
}

@Test func artworkLaunchFollowsActualParentFramesInsteadOfTheScreenSide() throws {
  let left = CGRect(x: 20, y: 130, width: 177, height: 212)
  let right = left.offsetBy(dx: 185, dy: 0)
  let next = left.offsetBy(dx: 0, dy: 275)
  let a = try #require(RelatedArtworkPath(source: left, target: right))
  let b = try #require(RelatedArtworkPath(source: left, target: next))
  let c = try #require(RelatedArtworkPath(source: right, target: next))
  #expect(a.crossesSeam && left.contains(a.origin))
  #expect(a.translation.x < -90 && a.translation.y == 0)
  #expect(b.crossesSeam && b.translation.x == 0 && b.translation.y < -90)
  #expect(c.crossesSeam && right.contains(c.origin))
  #expect(c.translation.x > 90 && c.translation.y < -90)
  let scrolled = try #require(RelatedArtworkPath(
    source: right.offsetBy(dx: 0, dy: -75), target: next.offsetBy(dx: 0, dy: -75)))
  #expect(scrolled.translation == c.translation)
  let distant = try #require(RelatedArtworkPath(source: left, target: next.offsetBy(dx: 0, dy: 600)))
  #expect(!distant.crossesSeam && abs(distant.translation.y) <= next.height / 2)
  #expect(RelatedArtworkPath(source: left, target: left) == nil)
}

@MainActor @Test func relatedSourcesRemainIndependentAcrossInterleavedDecodes() throws {
  let ledger = ArtworkArrivalQueue()
  ledger.stage([25,26,27,28], existing: [1], batch: .related, sourceID: 1)
  ledger.stage([31,32], existing: [1,25], batch: .related, sourceID: 25)
  #expect(ledger.take(26, visible: false, reduceMotion: false) == nil)
  let later = try #require(ledger.take(26, visible: true, reduceMotion: false))
  let other = try #require(ledger.take(31, visible: true, reduceMotion: false))
  let first = try #require(ledger.take(25, visible: true, reduceMotion: false))
  #expect(later.sourceID == 1 && later.sequence == 1)
  #expect(first.sourceID == 1 && first.sequence == 0)
  #expect(other.sourceID == 25 && other.sequence == 0)
  #expect(ledger.take(25, visible: true, reduceMotion: false) == nil)
  #expect(ledger.take(32, visible: true, reduceMotion: true) == nil)
  #expect(ledger.take(32, visible: true, reduceMotion: false) == nil)
  ledger.stage([13,14], existing: [1,25,26,27,28], batch: .refresh)
  #expect(!ledger.contains(27) && !ledger.contains(28))
}

@MainActor @Test func onlyFreshRelatedCardsReserveAnUnpaintedSlot() throws {
  let ledger = ArtworkArrivalQueue()
  ledger.stage([1, 2], existing: [], batch: .initial)
  ledger.stage([25,26], existing: [1, 2], batch: .related, sourceID: 1)
  #expect(ledger.contains(1) && !ledger.awaitsSurface(1))
  #expect(ledger.awaitsSurface(25) && ledger.awaitsSurface(26))
  ledger.settleUnavailableSurface(25)
  ledger.settleUnavailableSurface(1)
  #expect(!ledger.contains(25) && ledger.contains(1))
  #expect(ledger.take(26, visible: false, reduceMotion: false) == nil)
  #expect(ledger.awaitsSurface(26))
  _ = try #require(ledger.take(26, visible: true, reduceMotion: false))
  #expect(!ledger.awaitsSurface(26))
  ledger.stage([25,26], existing: [25,26], batch: .refresh)
  #expect(!ledger.contains(25) && !ledger.contains(26))
}

@MainActor @Test func startWaveAfterColdPresentationAndKeepOutOfOrderSiblingsStaggered() throws {
  let queue = ArtworkArrivalQueue()
  queue.stage([25,26,27,28], existing: [1], batch: .related, sourceID: 1)
  let third = try #require(queue.take(27, visible: true, reduceMotion: false))
  let second = try #require(queue.take(26, visible: true, reduceMotion: false))
  let first = try #require(queue.take(25, visible: true, reduceMotion: false))
  let t3 = queue.presentationDelay(third, now: 101)
  let t2 = 103.34 + queue.presentationDelay(second, now: 103.34)
  let t1 = 103.36 + queue.presentationDelay(first, now: 103.36)
  #expect(t3 > 0 && t3 < 0.4)
  #expect(t1 > 103.36 && abs(t2 - t1 - 0.062) < 0.0001)
}

@Test func relatedInsertionsKeepExistingArtworkOnItsRail() {
  let regular = GalleryLayout.masonryColumns(
    ratios: [1, 1, 1, 1], columns: 2, cardWidth: 177, captionHeight: 54, spacing: 8)
  #expect(regular == [[0, 2], [1, 3]])
  let insertion = GalleryLayout.masonryColumns(
    ratios: [1, 1, 1, 1, 1], columns: 2, cardWidth: 177, captionHeight: 54, spacing: 8,
    keepingColumn: [0: 0, 2: 1, 3: 0, 4: 1])
  #expect(insertion == [[0, 3], [1, 2, 4]])
  let nested = GalleryLayout.masonryColumns(
    ratios: [1, 1, 1, 1, 1, 1], columns: 2, cardWidth: 177, captionHeight: 54, spacing: 8,
    keepingColumn: [0: 0, 1: 1, 3: 1, 4: 0, 5: 1])
  #expect(nested == [[0, 2, 4], [1, 3, 5]])
}

@MainActor @Test func reservingSpaceDoesNotConsumeTheDecodedArtworkTicket() {
  let q = ArtworkArrivalQueue()
  q.stage([1,2], existing: [], batch: .initial)
  #expect(q.freshRelatedSource(for: 1) == nil)
  q.stage([25,26], existing: [1,2], batch: .related, sourceID: 1)
  q.stage([31,32], existing: [1,2,25,26], batch: .related, sourceID: 25)
  #expect(q.freshRelatedSource(for: 26) == 1)
  #expect(q.freshRelatedSource(for: 31) == 25)
  #expect(q.take(26, visible: true, reduceMotion: false)?.sourceID == 1)
  #expect(q.freshRelatedSource(for: 26) == nil)
}

@Test @MainActor func ordinaryArtworkThresholdTracksTheViewportNotTheBatchBudget() {
  let queue = ArtworkArrivalQueue()
  queue.stage(Array(1...20), existing: [], batch: .initial)
  #expect(!queue.contains(11))
  queue.noteViewportTravel(220, at: 4)
  let armedBeforeNetwork = queue.crossing(11, edge: 1, at: 4.1)
  #expect(armedBeforeNetwork == .onward)
  queue.didDisplay(11)
  queue.didLeave(11)
  queue.noteViewportTravel(12, at: 7)
  queue.noteViewportTravel(-12, at: 7.03)
  #expect(queue.crossing(11, edge: -1, at: 7.04) == .steady)
  queue.didDisplay(11)
  queue.didLeave(11)
  queue.noteViewportTravel(210, at: 8)
  queue.noteViewportTravel(-210, at: 9)
  #expect(queue.crossing(11, edge: -1, at: 9.1) == .history)
  queue.didDisplay(11)
  #expect(queue.crossing(11, edge: -1, at: 17) == .steady)
  #expect(armedBeforeNetwork == .onward)
  #expect(queue.crossing(16, edge: 0, at: 17) == .develop)
  queue.stage([12,13,14], existing: [12,13,14], batch: .refresh)
  #expect(queue.crossing(11, edge: 1, at: 18) == .onward)
}
