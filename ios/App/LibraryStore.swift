import Foundation
import Observation
import PixShaftCore

@MainActor
@Observable
final class LibraryStore {
  private static let key = "readLater.v1"
  private static let mangaProgressKey = "mangaProgress.v1"
  private(set) var artworks: [Artwork]
  private var mangaProgress: [String: Int]

  init() {
    let data = UserDefaults.standard.data(forKey: Self.key)
    artworks = data.flatMap { try? JSONDecoder().decode([Artwork].self, from: $0) } ?? []
    mangaProgress =
      UserDefaults.standard.dictionary(forKey: Self.mangaProgressKey) as? [String: Int] ?? [:]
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

  func contains(_ id: Int64) -> Bool {
    artworks.contains { $0.id == id }
  }

  func toggle(_ artwork: Artwork) {
    var updated = artworks
    if let index = updated.firstIndex(where: { $0.id == artwork.id }) {
      updated.remove(at: index)
    } else {
      updated.insert(artwork, at: 0)
    }
    guard let data = try? JSONEncoder().encode(updated) else { return }
    UserDefaults.standard.set(data, forKey: Self.key)
    artworks = updated
  }
}
