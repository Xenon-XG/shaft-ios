import Foundation

public enum ContentFilterBackup {
  public static func export(_ filter: ContentFilter) throws -> Data {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    return try encoder.encode(Payload(contentFilter: filter))
  }

  public static func importing(_ data: Data, into current: ContentFilter) throws -> ContentFilter {
    let decoder = JSONDecoder()
    var result = current
    if let payload = try? decoder.decode(Payload.self, from: data) {
      result.mergeBlocklist(payload.contentFilter)
      return result
    }

    let payload = try decoder.decode(AndroidBackup.self, from: data)
    for item in payload.muteEntityList {
      switch item.type {
      case 0:
        if let json = item.tagJson,
          let tag = try? decoder.decode(AndroidTag.self, from: Data(json.utf8))
        {
          if let name = tag.name { result.blockTag(name) }
        }
      case 1:
        if item.id > 0 { result.artworks.insert(item.id) }
      case 2:
        if item.id > 0 { result.novels.insert(item.id) }
      case 3:
        if item.id > 0 { result.artists.insert(item.id) }
      default:
        continue
      }
    }
    return result
  }

  private struct Payload: Codable {
    let contentFilter: ContentFilter
  }

  private struct AndroidBackup: Decodable {
    struct Entry: Decodable {
      let id: Int64
      let type: Int
      let tagJson: String?
    }
    let muteEntityList: [Entry]
  }

  private struct AndroidTag: Decodable {
    let name: String?
  }
}
