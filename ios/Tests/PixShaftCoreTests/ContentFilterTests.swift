import Foundation
import Testing

@testable import PixShaftCore

@Test func filterCombinesNormalizedLabelsCreatorsAndAIStatus() throws {
  let bytes = Data(
    #"""
    {"id":22,"title":"Sample","creator":"Artist","creatorID":13,"pages":[],"pageCount":1,
     "caption":"","tags":["CAFÉ","插画"],"isBookmarked":false,"isAI":true}
    """#.utf8)
  let item = try JSONDecoder().decode(Artwork.self, from: bytes)
  var filter = ContentFilter()
  #expect(filter.allows(item))
  filter.aiVisibility = .exclude
  #expect(!filter.allows(item))
  filter.aiVisibility = .only
  #expect(filter.allows(item))
  filter.blockTag(" café ")
  #expect(!filter.allows(item))
  filter.unblockTag("CAFE\u{301}")
  #expect(filter.allows(item))
  filter.artists.insert(13)
  #expect(!filter.allows(item))
  filter.artists.remove(13)
  filter.artworks.insert(22)
  let batch = FeedBatch(items: [item], next: .web(2)).filtering { filter.allows($0) }
  #expect(batch.items.isEmpty)
  #expect(batch.next == .web(2))
}
