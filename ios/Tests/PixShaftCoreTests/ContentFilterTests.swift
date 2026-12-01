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

@Test func previousAndroidMuteBackupMergesTagsAndWorkKindsIntoCurrentList() throws {
  var current = ContentFilter()
  current.aiVisibility = .only
  current.artists.insert(23)
  let bytes = Data(
    #"""
    {"settings":{"irrelevant":true},"muteEntityList":[
      {"id":12,"type":0,"tagJson":"{\"name\":\"  Mixed Case \"}"},
      {"id":42,"type":1},{"id":42,"type":2},{"id":39,"type":3},{"id":0,"type":2}
    ]}
    """#.utf8)
  let merged = try ContentFilterBackup.importing(bytes, into: current)
  #expect(merged.tags == ["mixed case"])
  #expect(merged.artists == [23, 39])
  #expect(merged.artworks == [42])
  #expect(merged.novels == [42])
  #expect(merged.aiVisibility == .only)
  let backup = try ContentFilterBackup.export(merged)
  #expect(try ContentFilterBackup.importing(backup, into: current) == merged)
}
