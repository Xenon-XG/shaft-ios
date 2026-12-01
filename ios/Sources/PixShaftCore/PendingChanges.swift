import Foundation

public struct PendingChange: Codable, Identifiable, Equatable, Sendable {
  public enum Kind: String, Codable, Hashable, Sendable {
    case artworkBookmark
    case novelBookmark
    case artistFollow
  }

  public let id: UUID
  public let kind: Kind
  public let targetID: Int64
  public let enabled: Bool
  public let privately: Bool
  public let bookmarkVisibility: WorkVisibility?
  public let bookmarkTags: [String]?
  public let onlyIfNeeded: Bool?
  public fileprivate(set) var failure: String?

  public init(
    kind: Kind, targetID: Int64, enabled: Bool, privately: Bool = false,
    bookmarkVisibility: WorkVisibility? = nil, bookmarkTags: [String]? = nil,
    onlyIfNeeded: Bool? = nil
  ) {
    id = UUID()
    self.kind = kind
    self.targetID = targetID
    self.enabled = enabled
    self.privately = privately
    self.bookmarkVisibility = bookmarkVisibility
    self.bookmarkTags = bookmarkTags
    self.onlyIfNeeded = onlyIfNeeded
  }
}

public actor PendingChanges {
  private let directory: URL

  public init(directory: URL) { self.directory = directory }

  public func list(accountID: Int64) throws -> [PendingChange] {
    guard accountID > 0 else { throw PixivError.authenticationRequired }
    let source = file(for: accountID)
    guard FileManager.default.fileExists(atPath: source.path) else { return [] }
    return try JSONDecoder().decode([PendingChange].self, from: Data(contentsOf: source))
  }

  public func enqueue(_ change: PendingChange, accountID: Int64) throws {
    _ = try enqueue([change], accountID: accountID)
  }

  public func enqueue(_ incoming: [PendingChange], accountID: Int64) throws -> [PendingChange] {
    guard incoming.allSatisfy({ $0.targetID > 0 }) else { throw PixivError.invalidURL }
    let previous = try list(accountID: accountID)
    guard !incoming.isEmpty else { return previous }
    try Task.checkCancellation()
    var replaced = Set<Target>()
    let latest = incoming.reversed().filter { replaced.insert(Target($0)).inserted }.reversed()
    let changes = previous.filter { !replaced.contains(Target($0)) } + latest
    try save(changes, accountID: accountID)
    return changes
  }

  private struct Target: Hashable {
    let kind: PendingChange.Kind
    let id: Int64

    init(_ change: PendingChange) {
      kind = change.kind
      id = change.targetID
    }
  }

  public func setFailure(_ message: String?, id: UUID, accountID: Int64) throws {
    var changes = try list(accountID: accountID)
    guard let index = changes.firstIndex(where: { $0.id == id }) else { return }
    changes[index].failure = message
    try save(changes, accountID: accountID)
  }

  public func remove(_ id: UUID, accountID: Int64) throws {
    var changes = try list(accountID: accountID)
    guard let index = changes.firstIndex(where: { $0.id == id }) else { return }
    changes.remove(at: index)
    try save(changes, accountID: accountID)
  }

  public func removeAll(accountID: Int64) throws {
    let source = file(for: accountID)
    if FileManager.default.fileExists(atPath: source.path) {
      try FileManager.default.removeItem(at: source)
    }
  }

  private func save(_ changes: [PendingChange], accountID: Int64) throws {
    if changes.isEmpty {
      try removeAll(accountID: accountID)
    } else {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
      let data = try JSONEncoder().encode(changes)
      try data.write(to: file(for: accountID), options: .atomic)
    }
  }

  private func file(for accountID: Int64) -> URL {
    directory.appending(path: "account-\(accountID).json")
  }
}
