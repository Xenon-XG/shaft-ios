import Foundation

public struct ShaftSavedCollection: Codable, Identifiable, Sendable {
  public struct Work: Codable, Identifiable, Sendable {
    public let id: Int64
    public let title: String
    public let thumbnail: URL?
  }

  public let id: String
  public let title: String
  public let category: String
  public let date: Date
  public let creatorID: Int64?
  public let artworkID: Int64?
  public let seriesID: Int64?
  public let works: [Work]

  public static func merge(
    _ existing: [Self], with imported: [Self]
  ) -> [Self] {
    var records: [String: Self] = [:]
    for collection in existing + imported where !collection.id.isEmpty {
      if let earlier = records[collection.id], earlier.date >= collection.date { continue }
      records[collection.id] = collection
    }
    return records.values.sorted { ($0.date, $0.id) > ($1.date, $1.id) }
  }
}

struct AndroidSavedCollections: Decodable {
  struct Feature: Decodable {
    let uuid: String
    let dateTime: Int64?
    let dataType: String?
    let name: String?
    let illustTitle: String?
    let illustJson: String?
    let illustID: Int64?
    let userID: Int64?
    let seriesId: Int64?

    var collection: ShaftSavedCollection? {
      guard !uuid.isEmpty, let dataType, !dataType.isEmpty else { return nil }
      let works = illustJson.flatMap { try? JSONDecoder().decode([Preview].self, from: Data($0.utf8)) }?
        .compactMap(\.work) ?? []
      var seen: Set<Int64> = []
      let title = [name, illustTitle, dataType].compactMap { $0 }.first { !$0.isEmpty } ?? dataType
      return ShaftSavedCollection(
        id: uuid, title: title, category: dataType,
        date: Date(timeIntervalSince1970: Double(dateTime ?? 0) / 1_000),
        creatorID: positive(userID), artworkID: positive(illustID), seriesID: positive(seriesId),
        works: works.filter { seen.insert($0.id).inserted })
    }

    private func positive(_ id: Int64?) -> Int64? { id.flatMap { $0 > 0 ? $0 : nil } }
  }

  private struct Preview: Decodable {
    let id: WireID?
    let title: String?
    let image_urls: AppArtwork.Images?
    let illust: PreviewArtwork?
    let x_restrict: Int?
    let sanity_level: Int?

    struct PreviewArtwork: Decodable {
      let id: WireID?
      let title: String?
      let image_urls: AppArtwork.Images?
      let x_restrict: Int?
      let sanity_level: Int?
    }

    var work: ShaftSavedCollection.Work? {
      guard let id = (illust?.id ?? id)?.value, id > 0,
        (illust?.x_restrict ?? x_restrict ?? 0) == 0,
        (illust?.sanity_level ?? sanity_level ?? 0) <= 4
      else { return nil }
      let images = illust?.image_urls ?? image_urls
      return .init(id: id, title: illust?.title ?? title ?? "Pixiv \(id)",
                   thumbnail: images?.thumbnail ?? images?.display)
    }
  }

  let featureEntityList: [Feature]

  var collections: [ShaftSavedCollection] {
    ShaftSavedCollection.merge([], with: featureEntityList.compactMap(\.collection))
  }
}
