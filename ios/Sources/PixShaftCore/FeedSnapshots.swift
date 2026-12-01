import Foundation

public struct FeedSnapshotKey: Sendable {
  fileprivate let accountID: Int64?
  fileprivate let name: String
}

extension ArtworkFeed {
  public func snapshotKey(accountID: Int64?) -> FeedSnapshotKey? {
    let name: String
    switch self {
    case .recommendations: name = "artwork-recommendations"
    case .latest(let category) where accountID != nil: name = "artwork-latest-\(category.rawValue)"
    case .ranking(let mode, let category, nil):
      name = "artwork-ranking-\(category.rawValue)-\(mode.rawValue)"
    default: return nil
    }
    return FeedSnapshotKey(accountID: accountID, name: name)
  }
}

extension NovelFeed {
  public func snapshotKey(accountID: Int64?) -> FeedSnapshotKey? {
    guard let accountID else { return nil }
    let name: String
    switch self {
    case .recommendations: name = "novel-recommendations"
    case .latest: name = "novel-latest"
    case .ranking(let mode, nil): name = "novel-ranking-\(mode.rawValue)"
    default: return nil
    }
    return FeedSnapshotKey(accountID: accountID, name: name)
  }
}

public actor FeedSnapshots {
  private let directory: URL

  public init(directory: URL) {
    self.directory = directory
  }

  public func load<Item: Decodable & Sendable>(for key: FeedSnapshotKey) -> [Item] {
    guard let data = try? Data(contentsOf: file(for: key)),
      let items = try? JSONDecoder().decode([Item].self, from: data)
    else { return [] }
    return items
  }

  public func save<Item: Encodable & Sendable>(_ items: [Item], for key: FeedSnapshotKey) {
    let folder = directory(for: key.accountID)
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try JSONEncoder().encode(Array(items.prefix(60))).write(to: file(for: key), options: .atomic)
    } catch {
      // A purgeable cache must never prevent a live feed from loading.
    }
  }

  public func remove(accountID: Int64) {
    try? FileManager.default.removeItem(at: directory(for: accountID))
  }

  private func directory(for accountID: Int64?) -> URL {
    directory.appending(
      path: accountID.map { "account-\($0)" } ?? "guest", directoryHint: .isDirectory)
  }

  private func file(for key: FeedSnapshotKey) -> URL {
    directory(for: key.accountID).appending(path: key.name + ".json")
  }
}
