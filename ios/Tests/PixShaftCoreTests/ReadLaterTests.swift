import Foundation
import Testing

@testable import PixShaftCore

@Test func readLaterSeparatesNovelAndArtworkIDsAndPreservesEarlierSaves() throws {
  let suite = "ReadLaterTests.\(UUID())"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let original = Data("""
    [{"id":56,"title":"海边","creator":"旧版","tags":["风景"],"pages":[],"pageCount":1,
      "caption":"","isBookmarked":false}]
    """.utf8)
  defaults.set(original, forKey: "readLater.v1")
  var library = ReadLaterLibrary(defaults: defaults)
  #expect(library.artworks.map(\.title) == ["海边"])
  let novel = readLaterNovel(56, title: "波浪")
  try library.toggle(novel)
  #expect(defaults.data(forKey: "readLater.v1") == original)

  let other = readLaterNovel(77, title: "月光")
  try library.merge(artworks: library.artworks, novels: [other, other, readLaterNovel(56, title: "旧标题")])
  var reopened = ReadLaterLibrary(defaults: defaults)
  #expect(reopened.novels.map(\.title) == ["波浪", "月光"])
  #expect(reopened.artworks.map(\.id) == [56])
  let results = ReadLaterOrder.newest.results(in: reopened.novels, query: "波浪")
  try reopened.remove(Set(results.map(\.id)), from: .novel)
  let afterRemoval = ReadLaterLibrary(defaults: defaults)
  #expect(afterRemoval.novels.map(\.id) == [77])
  #expect(afterRemoval.artworks.map(\.id) == [56])
  try reopened.toggle(other)
  #expect(ReadLaterLibrary(defaults: defaults).novels.isEmpty)
}

@Test func readLaterDoesNotReplaceUnreadableDataDuringMerge() throws {
  let suite = "ReadLaterTests.\(UUID())"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  let original = Data("[{".utf8)
  defaults.set(original, forKey: "readLater.v1")
  var library = ReadLaterLibrary(defaults: defaults)
  #expect(library.unreadable == [.artwork])
  let artwork = try JSONDecoder().decode(Artwork.self, from: Data("""
    {"id":3,"title":"山","creator":"作者","tags":[],"pages":[],"pageCount":1,
     "caption":"","isBookmarked":false}
    """.utf8))
  #expect(throws: CocoaError.self) {
    try library.merge(artworks: [artwork], novels: [readLaterNovel(12, title: "星光")])
  }
  #expect(defaults.data(forKey: "readLater.v1") == original)
  #expect(ReadLaterLibrary(defaults: defaults).novels.isEmpty)
}

@Test func readLaterSearchesAcrossFieldsAndSortsWithoutChangingSavedOrder() {
  let works = [readLaterNovel(18, title: "Book 12"), readLaterNovel(12, title: "Book 2")]
  #expect(ReadLaterOrder.newest.results(in: works, query: "  ").map(\.id) == [18, 12])
  #expect(ReadLaterOrder.title.results(in: works, query: "book").map(\.id) == [12, 18])
  #expect(ReadLaterOrder.oldest.results(in: works, query: "系列 Aoi 日出").map(\.id) == [12, 18])
  #expect(ReadLaterOrder.newest.results(in: works, query: "18 Sunrise").map(\.id) == [18])
  #expect(ReadLaterOrder.newest.results(in: works, query: "missing").isEmpty)
  #expect(works.map(\.id) == [18, 12])
}

private func readLaterNovel(_ id: Int64, title: String) -> Novel {
  Novel(id: id, title: title, creator: "Aoi", creatorID: nil, cover: nil, caption: "",
        tags: ["Sunrise"], textLength: nil, series: WorkSeries(id: 91, title: "系列"),
        isBookmarked: false, isAI: false, tagTranslations: ["Sunrise": ["日出"]])
}
