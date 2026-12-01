import Foundation
import Observation
import PixShaftCore

@MainActor
@Observable
final class LibraryStore {
  private static let key = "readLater.v1"
  private(set) var artworks: [Artwork]

  init() {
    let data = UserDefaults.standard.data(forKey: Self.key)
    artworks = data.flatMap { try? JSONDecoder().decode([Artwork].self, from: $0) } ?? []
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
