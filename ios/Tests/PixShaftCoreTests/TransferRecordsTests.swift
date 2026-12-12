import Foundation
import Testing

@testable import PixShaftCore

@Test func deviceTransferKeepsDistinctSavedWorksHistoryBlocksAndSynonyms() throws {
  let payload = Data(#"""
  {"transferRecords":{"records":[
    {"id":7,"recordType":1,"updatedTime":6000,"json":"{\"title\":\"看过\"}"},
    {"id":7,"recordType":2,"updatedTime":7000,"json":"{\"title\":\"读过\"}"},
    {"id":7,"recordType":3,"updatedTime":8000,"json":"{\"name\":\"作者\"}"},
    {"id":7,"recordType":4},{"id":8,"recordType":5},{"id":9,"recordType":6},
    {"id":11,"recordType":7,"updatedTime":100,"json":"{\"id\":11,\"title\":\"海\",\"x_restrict\":0,\"image_urls\":{\"medium\":\"https://i.pximg.net/a.jpg\"}}"},
    {"id":11,"recordType":8,"updatedTime":90,"json":"{\"id\":11,\"title\":\"旧标题\"}"},
    {"id":11,"recordType":8,"updatedTime":110,"json":"{\"id\":11,\"title\":\"山\"}"},
    {"id":12,"recordType":8,"json":"{\"id\":99,\"title\":\"不符\"}"},
    {"id":13,"recordType":8,"json":"invalid"},
    {"id":14,"recordType":8,"json":"{\"id\":14,\"title\":\"隐藏\",\"x_restrict\":1}"}
  ],"synonyms":"{\"version\":1,\"targets\":[{\"name\":\"海\",\"synonyms\":[{\"name\":\"ocean\"}]}]}"}}
  """#.utf8)
  let imported = try ShaftBackup.read(payload)
  for backup in [imported, try ShaftBackup.read(imported.encode(compressed: true))] {
    #expect(backup.readLater?.artworks.map(\.title) == ["海"])
    #expect(backup.readLater?.novels.map(\.title) == ["山"])
    #expect(backup.history?.map(\.title) == ["作者", "读过", "看过"])
    #expect(backup.contentFilter?.artworks == [7])
    #expect(backup.contentFilter?.novels == [8])
    #expect(backup.contentFilter?.artists == [9])
    #expect(backup.synonyms?.matching(["ocean"]).first?.name == "海")
  }
}

@Test func readLaterArchivesRejectExternalImageLocations() throws {
  let data = Data(#"""
  {"pixShaftVersion":1,"readLater":{"artworks":[],"novels":[
    {"id":1,"title":"Valid","creator":"Writer","caption":"","tags":[],"isBookmarked":false},
    {"id":2,"title":"Other site","creator":"Writer","cover":"https://example.com/a","caption":"","tags":[],"isBookmarked":false},
    {"id":3,"title":"Local","creator":"Writer","cover":"file:///tmp/file","caption":"","tags":[],"isBookmarked":false}
  ]}}
  """#.utf8)
  #expect(try ShaftBackup.read(data).readLater?.novels.map(\.id) == [1])
}
