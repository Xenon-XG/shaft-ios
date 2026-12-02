import Foundation
import Testing

@testable import PixShaftCore

@Test func shaft5BackupPreservesLegacySettingsCollectionsAndAccountSeparation() throws {
  let backup = Data(#"""
    {"settings":{"themeType":"DARK_MODE","lineCount":3,"saveViewHistory":false,"deleteAIIllust":true},
     "muteEntityList":[{"id":26,"type":3}],"searchEntityList":[],
     "illustHistoryEntityList":[{"illustID":291,"illustJson":"{\"title\":\"旧插画\"}","time":1700000000000,"type":0}],
     "featureEntityList":[{"uuid":"legacy-saved-illustrations","dateTime":1600000000000,
       "dataType":"插画作品","userID":26,"name":"插画精华","illustJson":"[{\"id\":291,\"title\":\"旧插画\",\"x_restrict\":0}]"}],
     "userEntityList":[{"userID":42,"loginTime":1600000000100,
       "userGson":"{\"refresh_token\":\"test-only-refresh\",\"user\":{\"id\":\"42\",\"name\":\"测试账号\"}}"}]}
    """#.utf8)
  let decoded = try ShaftBackup.read(backup)
  #expect(decoded.preferences?.appearance == "深色")
  #expect(decoded.preferences?.galleryColumns == 3)
  #expect(decoded.preferences?.recordHistory == false)
  #expect(decoded.preferences?.aiVisibility == .exclude)
  #expect(decoded.preferences?.accent == nil)
  #expect(decoded.preferences?.tabletTwoPane == nil)
  #expect(decoded.contentFilter?.artists == [26])
  #expect(decoded.history?.first?.title == "旧插画")
  let collection = try #require(decoded.savedCollections?.first)
  #expect(collection.title == "插画精华")
  #expect(collection.creatorID == 26)
  #expect(collection.works.map(\.id) == [291])
  #expect(try ShaftBackup.read(decoded.encode()).savedCollections?.first?.id == collection.id)
  #expect(!String(decoding: try decoded.encode(), as: UTF8.self).contains("test-only-refresh"))
  let account = try #require(ShaftAccountImport.read(GzipBackup.encode(backup)).first)
  #expect(account.user?.id == 42)
  #expect(account.refreshToken == "test-only-refresh")
  let migration = try ShaftMigrationFile.read(GzipBackup.encode(backup))
  #expect(migration.backup?.savedCollections?.first?.id == collection.id)
  #expect(migration.accounts.first?.user?.id == 42)
  #expect(migration.loginProfile == nil)
  let response = Data(#"{"access_token":"fixture-access","refresh_token":"fixture-rotated","user":{"id":42}}"#.utf8)
  #expect(try account.verifiedUser(in: JSONDecoder().decode(PixivTokens.self, from: response)).id == 42)
  let wrongResponse = Data(#"{"access_token":"fixture-access","refresh_token":"fixture-rotated","user":{"id":43}}"#.utf8)
  let wrong = try JSONDecoder().decode(PixivTokens.self, from: wrongResponse)
  #expect(throws: ShaftAccountImportError.accountMismatch) { try account.verifiedUser(in: wrong) }
}

@Test func shaftAccountAcceptsRefreshTokenAndOldClipboardDocuments() throws {
  let direct = try ShaftAccountImport.read(Data(" test-token_42== \n".utf8))
  #expect(direct.first?.refreshToken == "test-token_42==")
  let json = Data(#"{"refresh_token":"test-clipboard-token","user":{"id":9,"name":"示例"}}"#.utf8)
  #expect(try ShaftAccountImport.read(json).first?.user?.name == "示例")
  let wrapped = Data(#"{"response":{"refresh_token":"test-wrapped-token","user":{"id":10}}}"#.utf8)
  #expect(try ShaftAccountImport.read(wrapped).first?.user?.id == 10)
  let configuration = Data(#"{"client_id":"id","client_secret":"test-secret","hash_salt":"salt"}"#.utf8)
  #expect(throws: ShaftAccountImportError.invalidAccount) { try ShaftAccountImport.read(configuration) }
  #expect(throws: ShaftAccountImportError.invalidAccount) { try ShaftAccountImport.read(Data("[123]".utf8)) }
  let configImport = try ShaftMigrationFile.read(configuration)
  #expect(configImport.backup == nil)
  #expect(configImport.accounts.isEmpty)
  #expect(configImport.loginProfile?.clientID == "id")
  let token = Data("test-token".utf8)
  #expect(throws: ShaftBackupError.invalidBackup) { try ShaftMigrationFile.read(token) }
  #expect(try ShaftMigrationFile.read(token, allowingToken: true).accounts.count == 1)
}

@Test func shaftServiceCredentialsCannotBeImportedAsPixivAccounts() {
  let token = Data(" ps_rt_fixture_only ".utf8)
  let session = Data(#"{"access_token":"ps_at_fixture_only","refresh_token":"ps_rt_fixture_only","uid":42}"#.utf8)
  for source in [token, session] {
    #expect(throws: ShaftAccountImportError.shaftServiceToken) {
      try ShaftMigrationFile.read(source, allowingToken: true)
    }
  }
}

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func appBackupRoundTripsPortableSettingsAndOptionalHistory() throws {
  var filter = ContentFilter()
  filter.aiVisibility = .exclude
  filter.blockTag("Sample")
  let artist = PinnedArtist(
    Artist(id: 42, name: "Artist", handle: nil, avatar: nil, isFollowed: nil))
  let preferences = ShaftBackup.Preferences(
    appearance: "浅色", accent: "青绿", tabletTwoPane: true, recordHistory: false)
  let searches = ["novel": [RememberedSearch(text: "小说", pinned: true)]]
  let backup = ShaftBackup(
    preferences: preferences, contentFilter: filter, pinnedArtists: [artist], searches: searches)
  let compressed = try backup.encode(compressed: true)
  #expect(compressed.starts(with: [0x1f, 0x8b]))
  let restored = try ShaftBackup.read(compressed)
  #expect(restored.preferences == preferences)
  #expect(restored.contentFilter == filter)
  #expect(restored.pinnedArtists == [artist])
  #expect(restored.searches == searches)
  #expect(restored.history == nil)
  #expect(throws: ShaftBackupError.invalidBackup) {
    _ = try ShaftBackup.read(Data(compressed.dropLast(3)))
  }
  #expect(throws: ShaftBackupError.unsupportedVersion) {
    _ = try ShaftBackup.read(Data(#"{"pixShaftVersion":100}"#.utf8))
  }
}

@Test func androidBackupReadsHistoryBlocklistPinsAndSearchRowsWithoutCredentials() throws {
  let data = Data(
    #"""
    {"settings":{"aria2RpcSecret":"legacy-test-secret"},
     "userEntityList":[{"refresh_token":"test-refresh-token"}],
     "muteEntityList":[{"id":1,"type":0,"tagJson":"{\"name\":\"blocked\"}"}],
     "illustHistoryEntityList":[{"illustID":12,"illustJson":"{\"title\":\"old artwork\"}","time":1234,"type":0}],
     "pinnedUserEntityList":[{"id":22,"json":"{\"id\":22,\"name\":\"Artist\"}","entityType":2,"recordType":9,"updatedTime":2000}],
     "searchEntityList":[{"keyword":"older","searchType":0,"searchTime":1000,"pinned":false},
                        {"keyword":"artist","searchType":2,"searchTime":2000,"pinned":true},
                        {"keyword":"latest","searchType":0,"searchTime":3000,"pinned":true}]}
    """#.utf8)
  let imported = try ShaftBackup.read(GzipBackup.encode(data))
  #expect(imported.preferences == nil)
  #expect(imported.contentFilter?.tags == ["blocked"])
  #expect(imported.pinnedArtists?.map(\.id) == [22])
  #expect(imported.history?.first?.title == "old artwork")
  #expect(imported.history?.first?.date == Date(timeIntervalSince1970: 1.234))
  #expect(imported.searches?["artwork"]?.map(\.text) == ["latest", "older"])
  #expect(imported.searches?["artist"]?.first?.pinned == true)
  let exported = String(decoding: try imported.encode(), as: UTF8.self)
  #expect(!exported.contains("legacy-test-secret"))
  #expect(!exported.contains("test-refresh-token"))
}

@Test func localBackupImportRecognizesContentsRegardlessOfFilename() throws {
  let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  let android = Data(#"{"searchEntityList":[{"keyword":"云","searchType":0}]}"#.utf8)
  let plain = directory.appendingPathComponent("分享的备份.txt")
  let gzip = directory.appendingPathComponent("没有扩展名")
  try android.write(to: plain)
  try GzipBackup.encode(android).write(to: gzip)
  for file in [plain, gzip] {
    #expect(try ShaftBackup.read(from: file).searches?["artwork"]?.first?.text == "云")
  }

  let mislabeled = directory.appendingPathComponent("Shaft-Backup.json")
  try Data("ordinary text".utf8).write(to: mislabeled)
  #expect(throws: ShaftBackupError.invalidBackup) { try ShaftBackup.read(from: mislabeled) }
  try Data(#"{"pixShaftVersion":100}"#.utf8).write(to: mislabeled)
  #expect(throws: ShaftBackupError.unsupportedVersion) { try ShaftBackup.read(from: mislabeled) }
}

@Test func localBackupImportRejectsOversizedFiles() throws {
  let file = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data().write(to: file)
  defer { try? FileManager.default.removeItem(at: file) }
  let handle = try FileHandle(forWritingTo: file)
  defer { try? handle.close() }
  try handle.truncate(atOffset: UInt64(GzipBackup.maximumSize) + 1)
  #expect(throws: ShaftBackupError.tooLarge) { try ShaftBackup.read(from: file) }
}

@Test func backupEncodingSortsSetsForStableComparisonAcrossRuns() throws {
  var filter = ContentFilter()
  filter.artists = [24, 3, 12]
  for tag in ["z", "a", "m"] { filter.blockTag(tag) }
  let backup = ShaftBackup(contentFilter: filter)
  let bytes = try backup.encode()
  let json = String(decoding: bytes, as: UTF8.self)
  #expect(json.contains(#""artists":[3,12,24]"#))
  #expect(json.contains(#""tags":["a","m","z"]"#))
  let roundTrip = try ShaftBackup.read(bytes)
  #expect(try roundTrip.encode() == bytes)
}

@Test func automaticWebDAVSkipsAnExistingBackupAndRecreatesAMissingOne() async throws {
  let root = try #require(WebDAVLocation(endpoint: "https://dav.example.test/", folder: "Shaft"))
  let name = "PixShaft-Backup_20261201T010203123Z_iOS_test.json.gz"
  let backup = ShaftBackup(searches: ["artwork": [RememberedSearch(text: "tag", pinned: true)]])

  for exists in [true, false] {
    let transport = PixivClient { request in
      let url = try #require(request.url)
      #expect(!request.allowsCellularAccess)
      #if canImport(Darwin)
        #expect(!request.allowsExpensiveNetworkAccess)
        #expect(!request.allowsConstrainedNetworkAccess)
      #endif
      let status: Int
      let data: Data
      if request.httpMethod == "PROPFIND" {
        #expect(url.path == "/Shaft")
        #expect(request.value(forHTTPHeaderField: "Depth") == "1")
        let file = exists ? "<d:response><d:href>/Shaft/\(name)</d:href></d:response>" : ""
        data = Data("<d:multistatus xmlns:d=\"DAV:\">\(file)</d:multistatus>".utf8)
        status = 207
      } else {
        #expect(!exists)
        #expect(request.httpMethod == "MKCOL" || request.httpMethod == "PUT")
        data = Data()
        status = request.httpMethod == "MKCOL" ? 405 : 201
      }
      let response = try #require(
        HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
      return (data, response)
    }
    let client = WebDAVBackupClient(
      location: root, username: "", password: "", transport: transport, unmeteredNetworkOnly: true)
    let file = try await client.upload(backup, unlessPresent: name)
    #expect((file == name) == exists)
  }
}

@Test func webDAVLimitsOperationsToTheConfiguredDirectory() async throws {
  let location = try #require(
    WebDAVLocation(endpoint: "https://dav.example.test/root", folder: "apps/Shaft"))
  #expect(WebDAVLocation(endpoint: "http://dav.example.test/root", folder: "Shaft") == nil)
  #expect(WebDAVLocation(endpoint: "https://dav.example.test/root", folder: "apps/../Shaft") == nil)
  let androidName = "Shaft-Backup_20261130T010203Z_Android.json.gz"
  let iOSName = "PixShaft-Backup_20261201T010203123Z_iOS_test.json.gz"
  let xml = """
    <?xml version="1.0" encoding="UTF-8"?>
    <d:multistatus xmlns:d="DAV:">
      <d:response><d:href>/root/apps/Shaft/</d:href><d:propstat><d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop></d:propstat></d:response>
      <d:response><d:href>/root/apps/Shaft/\(androidName)</d:href><d:propstat><d:prop><d:getcontentlength>42</d:getcontentlength></d:prop></d:propstat></d:response>
      <d:response><d:href>https://dav.example.test/root/apps/Shaft/\(iOSName)</d:href></d:response>
      <d:response><d:href>https://other.example.test/root/apps/Shaft/\(androidName)</d:href></d:response>
      <d:response><d:href>/root/apps/other/\(androidName)</d:href></d:response>
      <d:response><d:href>/root/apps/Shaft/extra/\(androidName)</d:href></d:response>
    </d:multistatus>
    """
  let user = "fixture-user"
  let password = "fixture-password"
  let authorization = "Basic " + Data("\(user):\(password)".utf8).base64EncodedString()
  let backup = ShaftBackup(searches: ["artist": [RememberedSearch(text: "pin", pinned: true)]])
  let transport = PixivClient { request in
    let url = try #require(request.url)
    #expect(url.host == "dav.example.test")
    #expect(request.value(forHTTPHeaderField: "Authorization") == authorization)
    let status: Int
    let bytes: Data
    switch request.httpMethod {
    case "PROPFIND":
      let depth = request.value(forHTTPHeaderField: "Depth")
      #expect(depth == "0" || depth == "1")
      #expect(url.path == (depth == "0" ? "/root" : "/root/apps/Shaft"))
      status = 207
      bytes = Data(xml.utf8)
    case "MKCOL":
      #expect(["/root/apps", "/root/apps/Shaft"].contains(url.path))
      status = 405
      bytes = Data()
    case "PUT":
      #expect(url.deletingLastPathComponent().path == "/root/apps/Shaft")
      #expect(url.lastPathComponent.hasSuffix(".json.gz"))
      #expect(request.value(forHTTPHeaderField: "If-None-Match") == "*")
      let body = try #require(request.httpBody)
      #expect(try ShaftBackup.read(body).searches == backup.searches)
      status = 201
      bytes = Data()
    case "GET":
      #expect(url.path == "/root/apps/Shaft/" + iOSName)
      status = 200
      bytes = try backup.encode(compressed: true)
    default:
      throw PixivError.unexpectedResponse
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil))
    return (bytes, response)
  }
  let client = WebDAVBackupClient(
    location: location, username: user, password: password, transport: transport)
  try await client.checkConnection()
  let files = try await client.backups()
  #expect(files.map(\.name) == [iOSName, androidName])
  #expect(files.last?.bytes == 42)
  let file = try #require(files.first)
  #expect(try await client.download(file).searches == backup.searches)
  #expect(try await client.upload(backup).hasPrefix("PixShaft-Backup_"))
}
