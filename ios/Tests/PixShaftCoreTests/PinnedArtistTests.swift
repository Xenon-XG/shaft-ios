import Foundation
import Testing

@testable import PixShaftCore

@Test func pinnedArtistsRestoreAndroidRowsAndKeepNewerLocalPins() throws {
  let backup = Data(
    #"""
    {"pinnedUserEntityList":[
      {"id":11,"json":"{\"id\":11,\"name\":\"Old name\"}","entityType":2,"recordType":9,"updatedTime":1000},
      {"id":22,"json":"{\"id\":22,\"name\":\"Android pin\",\"profile_image_urls\":{\"medium\":\"https://i.pximg.net/img.png\"}}","entityType":2,"recordType":9,"updatedTime":2000},
      {"id":33,"json":"{\"id\":444,\"name\":\"Wrong artist\"}","entityType":2,"recordType":9,"updatedTime":3000},
      {"id":44,"json":"corrupt","entityType":2,"recordType":9,"updatedTime":4000}
    ]}
    """#.utf8)
  let local = PinnedArtist(
    Artist(id: 11, name: "Current name", handle: nil, avatar: nil, isFollowed: nil))
  let merged = try PinnedArtistsBackup.restore(backup, into: [local])
  #expect(merged.map(\.id) == [11, 22])
  #expect(merged.map(\.name) == ["Current name", "Android pin"])
  #expect(merged.last?.avatar?.host == "i.pximg.net")
  let exported = try PinnedArtistsBackup.export(merged)
  #expect(try PinnedArtistsBackup.restore(exported, into: []) == merged)
}
