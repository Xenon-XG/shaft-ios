import Foundation

public struct PixivSessionVault: Codable, Sendable {
  public struct Session: Codable, Sendable {
    public let refreshToken: String
    public let user: PixivTokens.User

    public init(refreshToken: String, user: PixivTokens.User) {
      self.refreshToken = refreshToken
      self.user = user
    }
  }

  public var sessions: [Session]
  public var activeID: Int64?

  public init(sessions: [Session] = [], activeID: Int64? = nil) {
    self.sessions = sessions
    self.activeID = activeID
  }

  public var activeSession: Session? { sessions.first { $0.user.id == activeID } }

  public static func restore(
    for key: String, canMigrateLegacy: Bool,
    read: (String) throws -> Data?, write: (Data?, String) throws -> Void
  ) throws -> Self {
    let decoder = JSONDecoder()
    if let saved = try read(key) { return try decoder.decode(Self.self, from: saved) }
    guard canMigrateLegacy else { return Self() }

    let legacyOwnerKey = "pixiv-legacy-vault-owner-v3"
    let expectedOwner = Data(key.utf8)
    if let owner = try read(legacyOwnerKey), owner != expectedOwner { return Self() }

    let multiAccountKey = "pixiv-sessions-v2"
    let legacyKey = "pixiv-session"
    let imported: Self
    if let old = try read(multiAccountKey) {
      imported = try decoder.decode(Self.self, from: old)
    } else if let legacy = try read(legacyKey) {
      let session = try decoder.decode(Session.self, from: legacy)
      imported = Self(sessions: [session], activeID: session.user.id)
    } else {
      return Self()
    }

    try write(expectedOwner, legacyOwnerKey)
    try write(JSONEncoder().encode(imported), key)
    try? write(nil, multiAccountKey)
    try? write(nil, legacyKey)
    return imported
  }
}
