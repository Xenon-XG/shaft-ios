import Foundation
import Testing

@testable import PixShaftCore

@Test func deviceLoginProfileValidatesAndRoundTripsTheThreeConfigurationFields() throws {
  #expect(PixivLoginProfile(clientID: "id", clientSecret: "secret", hashSalt: "  ") == nil)
  #expect(PixivLoginProfile(clientID: "id\nother", clientSecret: "secret", hashSalt: "salt") == nil)
  let profile = try #require(
    PixivLoginProfile(clientID: " id ", clientSecret: " secret\n", hashSalt: " salt "))
  let decoded = try JSONDecoder().decode(PixivLoginProfile.self, from: JSONEncoder().encode(profile))
  #expect(decoded.clientID == "id")
  #expect(decoded.configuration.clientSecret == "secret")
  #expect(decoded.hashSalt == "salt")
  #expect(throws: DecodingError.self) {
    try JSONDecoder().decode(PixivLoginProfile.self, from: Data(
      #"{"clientID":"id","clientSecret":"","hashSalt":"salt"}"#.utf8))
  }
}

@Test func onlyTheBundledClientCanMigrateLegacyPixivAccounts() throws {
  var storage: [String: Data] = [
    "pixiv-session": Data(#"{"refreshToken":"sample-token","user":{"id":12,"name":"Guest"}}"#.utf8)
  ]
  let custom = try PixivSessionVault.restore(
    for: "custom", canMigrateLegacy: false,
    read: { storage[$0] }, write: { storage[$1] = $0 })
  #expect(custom.sessions.isEmpty)
  #expect(storage["pixiv-session"] != nil)

  let migrated = try PixivSessionVault.restore(
    for: "bundled", canMigrateLegacy: true,
    read: { storage[$0] }, write: { storage[$1] = $0 })
  #expect(migrated.activeSession?.user.id == 12)
  #expect(storage["pixiv-session"] == nil)
  let reopened = try PixivSessionVault.restore(
    for: "bundled", canMigrateLegacy: true,
    read: { storage[$0] }, write: { storage[$1] = $0 })
  #expect(reopened.activeSession?.refreshToken == "sample-token")
  #expect(storage["custom"] == nil)
}

@Test func interruptionDuringVaultMigrationRetainsTheRecordsForTheirOriginalClient() throws {
  enum FixtureError: Error { case unavailable }
  var storage: [String: Data] = [
    "pixiv-sessions-v2": Data(
      #"{"activeID":2,"sessions":[{"refreshToken":"test","user":{"id":2,"name":"Viewer"}}]}"#.utf8)
  ]
  #expect(throws: FixtureError.unavailable) {
    _ = try PixivSessionVault.restore(
      for: "original", canMigrateLegacy: true,
      read: { storage[$0] }, write: { data, key in
        if key == "original" { throw FixtureError.unavailable }
        storage[key] = data
      })
  }
  let different = try PixivSessionVault.restore(
    for: "different-bundle-profile", canMigrateLegacy: true,
    read: { storage[$0] }, write: { storage[$1] = $0 })
  #expect(different.sessions.isEmpty)
  let recovered = try PixivSessionVault.restore(
    for: "original", canMigrateLegacy: true,
    read: { storage[$0] }, write: { storage[$1] = $0 })
  #expect(recovered.activeSession?.user.id == 2)
  #expect(storage["pixiv-sessions-v2"] == nil)
}
