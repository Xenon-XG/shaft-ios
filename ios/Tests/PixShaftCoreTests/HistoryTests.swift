import Foundation
import Testing

@testable import PixShaftCore

@Test func androidBackupsMergeWithLocalHistoryAndKeepOriginalDates() async throws {
  let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let file = directory.appending(path: "history.json")
  let history = BrowsingHistory(file: file)
  let date = Date(timeIntervalSince1970: 1_680_000_000)
  let local = HistoryEntry(kind: .artwork, targetID: 11, title: "Local", thumbnail: nil, date: date)
  _ = try await history.record(local)
  let old = Data(
    #"""
    {"illustHistoryEntityList":[
      {"illustID":11,"illustJson":"{\"title\":\"Older\",\"id\":11}","time":1679999000000,"type":0},
      {"illustID":38,"illustJson":"{\"title\":\"Novel\",\"id\":38}","time":1679999100000,"type":1}
    ],"preferences":{"ui":"replacement"}}
    """#.utf8)
  _ = try await history.restore(old)
  let android = Data(
    #"""
    {"illustHistory":[],"userHistory":[
      {"id":99,"json":"{\"name\":\"Artist\",\"profile_image_urls\":{\"medium\":\"https://example.test/artist.jpg\"}}","updatedTime":1690000000000}
    ]}
    """#.utf8)
  let merged = try await history.restore(android)
  #expect(merged.map(\.link) == [.artist(99), .artwork(11), .novel(38)])
  #expect(merged[0].thumbnail == nil)
  #expect(merged[1] == local)
  #expect(merged[2].date.timeIntervalSince1970 == 1_679_999_100)
  let reopened = BrowsingHistory(file: file)
  #expect(try await reopened.entries() == merged)

  let restored = BrowsingHistory(file: directory.appending(path: "restored.json"))
  let native = try await history.export()
  #expect(try await restored.restore(native) == merged)
  await #expect(throws: CocoaError.self) {
    _ = try await restored.restore(Data(#"{"unrelated":[]}"#.utf8))
  }
  #expect(try await restored.entries() == merged)
}
