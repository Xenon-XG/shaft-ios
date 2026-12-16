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

@Test func savedFiltersSurviveRelaunchBackupAndIndependentSearchScopes() throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let file = directory.appending(path: "SearchHistory.json")
  var history = try SearchHistory(file: file)
  var art = SearchOptions()
  art.sort = .oldest
  art.match = .exactTag
  art.startDate = "2025-01-01"
  art.endDate = "2025-02-01"
  art.media = .manga
  art.bookmarkTagMinimum = 7_500
  art.aiVisibility = .exclude
  art.bookmarks = .init(minimum: 500, maximum: 12_000)
  art.shape = .portrait
  art.width = .init(minimum: 900)
  art.hideBookmarked = true
  var novel = SearchOptions()
  novel.match = .novelText
  novel.lengthUnit = .minutes
  novel.length = .init(minimum: 20, maximum: 60)
  novel.originalOnly = true
  novel.language = "ja"
  try history.savePreset("  coast dawn  ", options: art, in: .artwork)
  try history.record("coast dawn", in: .novel, options: novel)
  let recent = try #require(history.entries(in: .novel).first)
  try history.togglePin(recent, in: .novel)
  try history.record("coast dawn", in: .artwork, options: SearchOptions())
  let restored = try SearchHistory(file: file)
  let fromDisk = try #require(restored.entries(in: .artwork).first)
  #expect(fromDisk.text == "coast dawn")
  #expect(fromDisk.pinned && fromDisk.hasFilters)
  #expect(fromDisk.restoredOptions(in: .artwork, signedIn: true) == art)
  let guest = fromDisk.restoredOptions(in: .artwork, signedIn: false)
  #expect(guest.bookmarkTagMinimum == 7_500)
  #expect(guest.sort == .oldest && guest.media == .manga)
  #expect(guest.shape == nil && guest.width.minimum == nil && !guest.hideBookmarked)
  #expect(fromDisk.options == art)
  let encoded = try ShaftBackup(searches: restored.records).encode(compressed: true)
  let decoded = try ShaftBackup.read(encoded)
  #expect(decoded.searches == restored.records)
  #expect(decoded.searches?["novel"]?.first?.options == novel)
  #expect(decoded.searches?["artist"] == nil)
  art.sort = .newest
  try history.savePreset("coast dawn", options: art, in: .artwork)
  try history.merge(restored.records)
  #expect(history.entries(in: .artwork).count == 1)
  #expect(history.entries(in: .artwork).first?.options == art)
  #expect(history.entries(in: .novel).first?.options == novel)
}

@Test func priorPinsAndUnknownFilterVersionsStillLoadAndMerge() throws {
  let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let legacy = Data(#"{"artwork":[{"text":"dawn","pinned":true},{"text":"sky","pinned":true,"exactTag":true},{"text":"sun","pinned":true,"options":{"sort":"future"}}]}"#.utf8)
  var history = try SearchHistory(file: directory.appending(path: "history.json"), legacy: legacy)
  let rows = history.entries(in: .artwork)
  try #require(rows.count == 3)
  #expect(rows[0].restoredOptions(in: .artwork, signedIn: true) == SearchOptions())
  #expect(rows[1].restoredOptions(in: .artwork, signedIn: false).match == .exactTag)
  #expect(rows[2].pinned && rows[2].options == nil)
  var selection = SearchOptions()
  selection.sort = .popular
  selection.bookmarkTagMinimum = 30_000
  try history.merge(["artwork": [RememberedSearch(text: "dawn", pinned: true, options: selection)]])
  let updated = try #require(history.entries(in: .artwork).first { $0.text == "dawn" })
  #expect(updated.options == selection)
  #expect(updated.restoredOptions(in: .artwork, signedIn: false).sort == .newest)
  #expect(updated.restoredOptions(in: .artwork, signedIn: true).sort == .popular)
}

@Test func bookmarkTagShortcutsPreserveIOSAndLegacyValuesInBothRequestPaths() {
  let expected = [100, 300, 500, 1_000, 2_000, 5_000, 7_500, 10_000, 20_000, 30_000, 50_000, 100_000]
  #expect(SearchOptions.bookmarkTagPresets == expected)
  for value in expected {
    var selected = SearchOptions()
    selected.bookmarkTagMinimum = value
    let word = "coast \(value)users入り"
    let app = selected.appParameters(word: "coast", novel: false)
    let web = selected.webParameters(word: "coast", page: 1, novel: false)
    let appWord = app.first { $0.0 == "word" }?.1
    let guestWord = web.first { $0.0 == "word" }?.1
    let guestMode = web.first { $0.0 == "mode" }?.1
    #expect(appWord == word)
    #expect(guestWord == word)
    #expect(guestMode == "safe")
  }
}
