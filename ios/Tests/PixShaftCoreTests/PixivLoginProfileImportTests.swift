import Foundation
import Testing

@testable import PixShaftCore

@Test func loginProfileImportsLiteralXCConfigSettings() throws {
  let text = """
    // Optional local overrides for a Pixiv mobile OAuth client.
    PIXIV_CLIENT_ID =
    PIXIV_CLIENT_ID = fixture-id   // local override
    PIXIV_CLIENT_SECRET = "a+b//c==" // quoted literal
    PIXIV_CLIENT_HASH_SALT = fixture=salt
    #include? "Local.xcconfig"
    OTHER_SETTING = $(inherited)
    """
  let windowsText = "\u{feff}" + text.replacingOccurrences(of: "\n", with: "\r\n")
  let profile = try PixivLoginProfile.importing(Data(windowsText.utf8))
  #expect(profile.clientID == "fixture-id")
  #expect(profile.clientSecret == "a+b//c==")
  #expect(profile.hashSalt == "fixture=salt")
}

@Test func loginProfileImportsJSONFieldNamesAndExistingKeychainEncoding() throws {
  let profile = try #require(PixivLoginProfile(clientID: "id", clientSecret: "secret", hashSalt: "salt"))
  let documents = [
    try JSONEncoder().encode(profile),
    Data(#"{"client_id":"id","client_secret":"secret","hash_salt":"salt","version":1}"#.utf8),
    Data(#"{"client_id":"id","client_secret":"secret","client_hash_salt":"salt"}"#.utf8),
    Data(#"{"PIXIV_CLIENT_ID":"id","PIXIV_CLIENT_SECRET":"secret","PIXIV_CLIENT_HASH_SALT":"salt"}"#.utf8),
  ]
  for document in documents {
    let imported = try PixivLoginProfile.importing(document)
    #expect(imported.clientID == profile.clientID)
    #expect(imported.clientSecret == profile.clientSecret)
    #expect(imported.hashSalt == profile.hashSalt)
  }
}

@Test func loginProfileImportRequiresThreeUnambiguousStringValues() {
  for invalid in [
    #"{"client_id":"id","client_secret":"sample-private-value"}"#,
    #"{"client_id":"id","client_secret":"sample-private-value","hash_salt":"  "}"#,
    #"{"client_id":"id","client_secret":3,"hash_salt":"salt"}"#,
    #"{"client_id":"id","clientID":"other","client_secret":"secret","hash_salt":"salt"}"#,
    #"{"client_id":"id","client_secret":"sample-private-value\u0000","hash_salt":"salt"}"#,
    "PIXIV_CLIENT_ID = $(INHERITED_ID)\nPIXIV_CLIENT_SECRET = sample-private-value\nPIXIV_CLIENT_HASH_SALT = salt",
    "// Empty project template\nPIXIV_CLIENT_ID =\nPIXIV_CLIENT_SECRET =\nPIXIV_CLIENT_HASH_SALT =",
    "#include \"Local.xcconfig\"",
  ] {
    #expect(throws: PixivLoginProfileImportError.invalidFields) { try PixivLoginProfile.importing(Data(invalid.utf8)) }
  }
  #expect(PixivLoginProfileImportError.invalidFields.localizedDescription.contains("sample-private-value") == false)
}

@Test func loginProfileImportRejectsMalformedAndOversizedFiles() throws {
  for invalid in [
    Data([0xff, 0xfe, 0x5b]), Data("{broken JSON".utf8), Data("[]".utf8),
    Data("PIXIV_CLIENT_SECRET = \"unterminated".utf8),
  ] {
    #expect(throws: PixivLoginProfileImportError.invalidFormat) { try PixivLoginProfile.importing(invalid) }
  }
  var document = Data(#"{"client_id":"id","client_secret":"secret","hash_salt":"salt"}"#.utf8)
  document.append(Data(repeating: 32, count: PixivLoginProfile.maximumImportBytes - document.count))
  #expect(try PixivLoginProfile.importing(document).clientID == "id")
  document.append(32)
  #expect(throws: PixivLoginProfileImportError.tooLarge) { try PixivLoginProfile.importing(document) }
}
