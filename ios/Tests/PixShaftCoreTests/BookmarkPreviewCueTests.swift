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
