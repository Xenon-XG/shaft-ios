import Foundation
import Testing

@testable import PixShaftCore

@Test func searchHistoryMigratesLegacyDefaultsAndKeepsMoreThanThirtySearches() throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let file = directory.appending(path: "SearchHistory.json")
  let legacy = Data(#"{"artwork":[{"text":"old search","pinned":false},{"text":"favorite","pinned":true}]}"#.utf8)

  var history = try SearchHistory(file: file, legacy: legacy)
  #expect(try SearchHistory(file: file).records == history.records)
  for id in 0..<40 {
    try history.record("search \(id)", in: .artwork, at: Date(timeIntervalSince1970: Double(id)))
  }
  try history.toggleTag("favorite", translation: "お気に入り", in: .novel)
  let restored = try SearchHistory(file: file, legacy: Data())
  #expect(restored.entries(in: .artwork).count == 42)
  #expect(restored.entries(in: .artwork).first?.text == "search 39")
  #expect(restored.entries(in: .artwork).contains { $0.text == "old search" && !$0.pinned })
  #expect(restored.entries(in: .novel).first?.tagTranslation == "お気に入り")
  #expect(restored.entries(in: .novel).first?.exactTag == true)

  try history.clear(pinned: false)
  #expect(try SearchHistory(file: file).entries(in: .artwork).map(\.text) == ["favorite"])
  #expect(try SearchHistory(file: file).entries(in: .novel).map(\.text) == ["favorite"])
}

@Test func searchHistoryMergesCompleteBackupsWithoutDuplicatingEntriesOrOverwritingPins() throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let file = directory.appending(path: "SearchHistory.json")
  let old = Date(timeIntervalSince1970: 100)
  let recent = Date(timeIntervalSince1970: 200)
  let archive = (0..<70).map { RememberedSearch(text: "saved \($0)", pinned: false, updatedAt: old) }

  var history = try SearchHistory(file: file)
  try history.record("tag", in: .novel, at: old)
  try history.merge(["novel": archive + [
    RememberedSearch(text: " tag ", pinned: true, exactTag: true, tagTranslation: "标签", updatedAt: recent),
  ]])
  let saved = try SearchHistory(file: file).entries(in: .novel)
  #expect(saved.count == 71)
  #expect(saved.first == RememberedSearch(text: "tag", pinned: true, exactTag: true, tagTranslation: "标签", updatedAt: recent))
  try history.record("tag", in: .novel, at: old)
  #expect(history.entries(in: .novel).first?.pinned == true)
  #expect(history.entries(in: .novel).first?.tagTranslation == "标签")
}

@Test func searchHistoryPreservesExistingDataWhenOpeningOrSavingFails() throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let file = directory.appending(path: "SearchHistory.json")
  let corrupted = Data("broken search history".utf8)
  try corrupted.write(to: file)
  #expect(throws: DecodingError.self) {
    _ = try SearchHistory(file: file, legacy: Data("{}".utf8))
  }
  #expect(try Data(contentsOf: file) == corrupted)

  let blockedDirectory = directory.appending(path: "nested")
  var history = try SearchHistory(file: blockedDirectory.appending(path: "SearchHistory.json"))
  try Data().write(to: blockedDirectory)
  #expect(throws: CocoaError.self) {
    try history.record("unsaved query", in: .artwork)
  }
  #expect(history.entries(in: .artwork).isEmpty)
}
