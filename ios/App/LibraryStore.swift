import Foundation
import Observation
import PixShaftCore

@MainActor
@Observable
final class LibraryStore {
  private static let mangaProgressKey = "mangaProgress.v1"
  private static let mangaBookmarksKey = "mangaPageBookmarks.v1"
  private var saved = ReadLaterLibrary()
  var artworks: [Artwork] { saved.artworks }
  var novels: [Novel] { saved.novels }
  var failure: String?
  private var mangaProgress: [String: Int]
  private var mangaBookmarks: [String: [Int]]

  init() {
    mangaProgress =
      UserDefaults.standard.dictionary(forKey: Self.mangaProgressKey) as? [String: Int] ?? [:]
    mangaBookmarks =
      UserDefaults.standard.dictionary(forKey: Self.mangaBookmarksKey) as? [String: [Int]] ?? [:]
    if !saved.unreadable.isEmpty {
      failure = "部分「稍后再看」数据无法读取。已保留原始记录。"
    }
  }

  func merge(artworks: [Artwork], novels: [Novel]) throws {
    try saved.merge(artworks: artworks, novels: novels)
  }

  func readingPage(for artworkID: Int64) -> Int? {
    mangaProgress[String(artworkID)]
  }

  func saveReadingPage(_ page: Int, for artworkID: Int64) {
    let key = String(artworkID)
    guard mangaProgress[key] != page else { return }
    mangaProgress[key] = page
    UserDefaults.standard.set(mangaProgress, forKey: Self.mangaProgressKey)
  }

  func bookmarkedPages(for artworkID: Int64) -> [Int] {
    mangaBookmarks[String(artworkID)] ?? []
  }

  func toggleBookmark(at page: Int, for artworkID: Int64) {
    guard page >= 0 else { return }
    let key = String(artworkID)
    var pages = Set(bookmarkedPages(for: artworkID))
    if !pages.insert(page).inserted { pages.remove(page) }
    mangaBookmarks[key] = pages.isEmpty ? nil : pages.sorted()
    UserDefaults.standard.set(mangaBookmarks, forKey: Self.mangaBookmarksKey)
  }

  func contains(_ id: Int64) -> Bool {
    artworks.contains { $0.id == id }
  }

  func toggle(_ artwork: Artwork) {
    do { try saved.toggle(artwork) }
    catch { failure = "无法更新「稍后再看」中的插画与漫画。" }
  }

  func containsNovel(_ id: Int64) -> Bool {
    novels.contains { $0.id == id }
  }

  func toggle(_ novel: Novel) {
    do { try saved.toggle(novel) }
    catch { failure = "无法更新「稍后再看」中的小说。" }
  }

  func remove(_ ids: Set<Int64>, from content: BookmarkContent) throws {
    try saved.remove(ids, from: content)
  }
}
