import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func guestRecommendationsUseWalkthroughAndFilterRestrictedWorks() async throws {
  let batch = try await fixtureClient().feed(.recommendations)
  let artwork = try #require(batch.artworks.first)
  #expect(batch.artworks.map(\.id) == [17])
  #expect(artwork.title == "An illustration")
  #expect(artwork.pages.count == 2)
  #expect(artwork.pages.last?.original?.lastPathComponent == "second.jpg")
  #expect(batch.next == nil)
}

@Test func signedInRankingPaginatesOnlyWithinItsEndpoint() async throws {
  let client = fixtureClient()
  let first = try await client.feed(.ranking(.weekly), access: testAccess)
  let next = try #require(first.next)
  let second = try await client.feed(.ranking(.weekly), cursor: next, access: testAccess)
  #expect(second.artworks.isEmpty)
  #expect(second.next == nil)

  let otherEndpoint = try #require(URL(string: "https://app-api.pixiv.net/v1/illust/detail"))
  await #expect(throws: PixivError.invalidURL) {
    try await client.feed(.ranking(.weekly), cursor: .app(otherEndpoint), access: testAccess)
  }
  let wrongHost = try #require(URL(string: "https://example.org/v1/illust/ranking"))
  await #expect(throws: PixivError.invalidURL) {
    try await client.feed(.ranking(.weekly), cursor: .app(wrongHost), access: testAccess)
  }
}

@Test func restrictedRankingsRequireAuthorizationAndDoNotReusePublicResults() async throws {
  let client = fixtureClient()
  let first = try await client.restrictedRanking(.daily, access: testAccess)
  #expect(first.artworks.map(\.id) == [18])
  let next = try #require(first.next)
  let second = try await client.restrictedRanking(.daily, cursor: next, access: testAccess)
  #expect(second.artworks.isEmpty)
  #expect(second.next == nil)
  let publicFeed = try await client.feed(.ranking(.weekly), access: testAccess)
  #expect(publicFeed.artworks.map(\.id) == [17])
  await #expect(throws: PixivError.authenticationRequired) {
    try await client.restrictedRanking(.daily, access: nil)
  }
  await #expect(throws: PixivError.invalidURL) {
    try await client.restrictedRanking(.weekly, cursor: next, access: testAccess)
  }
}

@Test func ratedSearchKeepsDefaultAndRequiresAccountForExplicitModes() async throws {
  let client = fixtureClient()
  let safe = try await client.feed(.search("scenery"), access: testAccess)
  #expect(safe.artworks.map(\.id) == [17])
  var options = SearchOptions()
  options.rating = .includeR18
  let mixed = try await client.feed(.search("scenery", options: options), access: testAccess)
  #expect(mixed.artworks.map(\.id) == [17, 18])
  options.rating = .r18Only
  let rated = try await client.feed(.search("scenery", options: options), access: testAccess)
  #expect(rated.artworks.map(\.id) == [18])
  let next = try #require(rated.next)
  let paged = try await client.feed(.search("scenery", options: options), cursor: next, access: testAccess)
  #expect(paged.artworks.map(\.id) == [28])
  let restrictedFeed = ArtworkFeed.search("scenery", options: options)
  await #expect(throws: PixivError.authenticationRequired) {
    try await client.feed(restrictedFeed)
  }
  await #expect(throws: PixivError.authenticationRequired) {
    try await client.feed(restrictedFeed, cursor: next)
  }
}

@Test func eligibleSearchWalksPastFilteredPagesButKeepsAContinuationAtItsBudget() async throws {
  let client = fixtureClient()
  var options = SearchOptions()
  options.rating = .r18Only
  var filter = ContentFilter()
  filter.blockTag("hidden scenic tag")
  let found = try await client.eligibleSearch(
    "paged scenery", options: options, access: testAccess, filter: filter)
  #expect(found.artworks.map(\.id) == [28])
  #expect(found.next == nil)

  let limited = try await client.eligibleSearch(
    "empty horizon", options: options, access: testAccess, filter: filter)
  #expect(limited.artworks.isEmpty)
  let continuation = try #require(limited.next)
  guard case .app(let url) = continuation else { throw PixivError.invalidURL }
  let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
  #expect(components.queryItems?.first(where: { $0.name == "offset" })?.value == "120")
  let end = try await client.eligibleSearch(
    "empty horizon", options: options, cursor: continuation, access: testAccess, filter: filter)
  #expect(end.artworks.isEmpty)
  #expect(end.next == nil)
  let chosen = options, localFilter = filter
  await #expect(throws: PixivError.authenticationRequired) {
    try await client.eligibleSearch("paged scenery", options: chosen, access: nil, filter: localFilter)
  }
  await #expect(throws: CancellationError.self) {
    try await client.eligibleSearch(
      "paged scenery", options: chosen, access: testAccess, filter: localFilter, mayContinue: { false })
  }
}

@Test func eligibleDetailsAreAuthenticatedAndDoNotRelaxNormalWorkDetails() async throws {
  let client = fixtureClient()
  let detail = try await client.eligibleArtwork(id: 18, access: testAccess)
  #expect(detail.title == "Mountain fixture")
  #expect(detail.pages.first?.image.lastPathComponent == "scenery.jpg")
  await #expect(throws: PixivError.authenticationRequired) {
    try await client.eligibleArtwork(id: 18, access: nil)
  }
  await #expect(throws: PixivError.unavailable) {
    try await client.artwork(id: 18, access: testAccess)
  }
  await #expect(throws: PixivError.unavailable) {
    try await client.eligibleArtwork(id: 20, access: testAccess)
  }
}

@Test func guestSearchEscapesItsPathAndQueryAndKeepsTheNextPage() async throws {
  let batch = try await fixtureClient().feed(.search("猫/犬 + &"))
  #expect(batch.artworks.map(\.id) == [921])
  #expect(batch.next == .web(2))
}

@Test func guestRankingDecodesTheLastPage() async throws {
  let batch = try await fixtureClient().feed(.ranking(.daily))
  #expect(batch.artworks.map(\.id) == [17])
  #expect(batch.artworks.first?.pageCount == 2)
  #expect(batch.next == nil)
}

@Test func detailCanLoadEveryPageForAGuest() async throws {
  let client = fixtureClient()
  let artwork = try await client.artwork(id: 17)
  let pages = try await client.pages(for: artwork)
  #expect(artwork.tags == ["flowers"])
  #expect(pages.count == 2)
  #expect(pages[1].width == 950)
  #expect(pages[1].original?.lastPathComponent == "second.jpg")
}

@Test func imageFetchSuppliesTheRefererAndNeverSendsAccountHeaders() async throws {
  let client = fixtureClient()
  let url = try #require(URL(string: "https://i.pximg.net/thumb.jpg"))
  let bytes = try await client.image(at: url)
  #expect(bytes == Data([1, 2, 3]))

  let notPixiv = try #require(URL(string: "https://i.pximg.net.example.org/thumb.jpg"))
  await #expect(throws: PixivError.invalidURL) { try await client.image(at: notPixiv) }
}

@Test func accountRequestReportsAuthExpiryAndSavesBookmarksPrivately() async throws {
  let client = fixtureClient()
  await #expect(throws: PixivError.authenticationRequired) {
    try await client.feed(.bookmarks(userID: 42, isPrivate: true), access: testAccess)
  }
  try await client.setBookmark(true, artworkID: 17, access: testAccess)
  try await client.setBookmark(false, artworkID: 17, access: testAccess)
}

@Test func oauthValidatesTheCallbackAndEncodesTheTokenRequest() async throws {
  let config = try #require(
    PixivOAuthConfiguration(
      clientID: "example-id",
      clientSecret: "fake + secret"))
  let login = config.loginURL(challenge: "abc-_")
  let components = try #require(URLComponents(url: login, resolvingAgainstBaseURL: false))
  #expect(components.host == "app-api.pixiv.net")
  #expect(
    components.queryItems?.contains(URLQueryItem(name: "code_challenge_method", value: "S256"))
      == true)
  let signup = config.loginURL(challenge: "abc-_", creatingAccount: true)
  #expect(signup.host == login.host)
  #expect(signup.path == "/web/v1/provisional-accounts/create")
  #expect(URLComponents(url: signup, resolvingAgainstBaseURL: false)?.queryItems == components.queryItems)

  let accepted = try #require(URL(string: "pixiv://account/login?code=a%2Bb"))
  #expect(PixivOAuthConfiguration.authorizationCode(from: accepted) == "a+b")
  for invalid in [
    "pixiv://other/login?code=1",
    "pixiv://account/elsewhere?code=1",
    "pixiv://account/login?code=1&code=2",
    "pixiv://account/login?code=1&error=access_denied",
    "https://account/login?code=1",
  ] {
    let url = try #require(URL(string: invalid))
    #expect(PixivOAuthConfiguration.authorizationCode(from: url) == nil)
  }

  let tokens = try await fixtureClient().exchange(
    .code("a+b", verifier: "verifier"), configuration: config,
    clientTime: "time", clientHash: "hash"
  )
  #expect(tokens.user?.id == 42)
  #expect(tokens.expiresIn == 3600)
}

@Test func oauthRefreshDistinguishesRevocationFromBadClientConfiguration() async throws {
  let config = try #require(PixivOAuthConfiguration(clientID: "example-id", clientSecret: "secret"))
  let client = fixtureClient()
  await #expect(throws: PixivError.sessionExpired) {
    try await client.exchange(
      .refresh("revoked"), configuration: config,
      clientTime: "time", clientHash: "hash")
  }
  await #expect(throws: PixivError.oauthClientRejected) {
    try await client.exchange(
      .refresh("wrong-client"), configuration: config,
      clientTime: "time", clientHash: "hash")
  }
  await #expect(throws: PixivError.refreshRejected) {
    try await client.exchange(
      .refresh("older-export"), configuration: config,
      clientTime: "time", clientHash: "hash")
  }
  let renewed = try await client.exchange(
    .refresh("valid"), configuration: config,
    clientTime: "time", clientHash: "hash")
  #expect(renewed.user == nil)
  #expect(renewed.refreshToken == "rotated")
}

@Test func restoresLegacyOAuthFromWrappedResponsesAndVerifiesTheAccount() async throws {
  let config = try #require(PixivOAuthConfiguration(clientID: "example-id", clientSecret: "secret"))
  let client = fixtureClient()
  let wrapped = Data(#"{"refresh_token":"wrapped","user":{"id":0,"user_id":"42"}}"#.utf8)
  let account = try #require(ShaftAccountImport.read(wrapped).first)
  let restored = try await client.restoreAccount(
    account, configuration: config, clientTime: "time", clientHash: "hash")
  #expect(restored.tokens.refreshToken == "rotated-wrapped")
  #expect(restored.tokens.expiresIn == 600)
  #expect(restored.user.id == 42)

  let missingUser = Data(#"{"refresh_token":"self-profile","user":{"id":42}}"#.utf8)
  let profile = try #require(ShaftAccountImport.read(missingUser).first)
  let resolved = try await client.restoreAccount(
    profile, configuration: config, clientTime: "time", clientHash: "hash")
  #expect(resolved.tokens.user == nil)
  #expect(resolved.user.id == 42)
  #expect(resolved.user.name == "Member")

  let wrong = Data(#"{"refresh_token":"self-profile","user":{"id":43}}"#.utf8)
  let wrongAccount = try #require(ShaftAccountImport.read(wrong).first)
  await #expect(throws: ShaftAccountImportError.accountMismatch) {
    try await client.restoreAccount(
      wrongAccount, configuration: config, clientTime: "time", clientHash: "hash")
  }
}

@Test func oauthRejectsContradictoryWrappedAndTopLevelCredentials() {
  let data = Data(#"""
    {"access_token":"first","refresh_token":"first-refresh",
     "response":{"access_token":"other","refresh_token":"other-refresh","user":{"id":42}}}
    """#.utf8)
  #expect(throws: DecodingError.self) { try JSONDecoder().decode(PixivTokens.self, from: data) }
}

@Test func artworkSearchAcceptsPositiveIDsAndPixivLinks() {
  #expect(Artwork.id(from: "1234") == 1234)
  #expect(Artwork.id(from: "https://www.pixiv.net/en/artworks/1234") == 1234)
  #expect(Artwork.id(from: "0") == nil)
  #expect(Artwork.id(from: "https://example.org/artworks/1234") == nil)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["PIXSHAFT_LIVE_TEST"] == "1"))
func liveGuestCanLoadArtworkAndAThumbnail() async throws {
  let client = PixivClient()
  let batch = try await client.feed(.recommendations)
  let artwork = try #require(batch.artworks.first { $0.thumbnail != nil })
  let thumbnail = try #require(artwork.thumbnail)
  let data = try await client.image(at: thumbnail)
  #expect(data.count > 1024)
  #expect(!artwork.pages.isEmpty)
  #expect(data.starts(with: [0xFF, 0xD8]) || data.starts(with: Data("RIFF".utf8)))
}

private let testAccess = PixivAccess(token: "fake-token", clientTime: "time", clientHash: "hash")

private func fixtureClient() -> PixivClient {
  PixivClient(transport: FixtureTransport.respond)
}

private enum FixtureTransport {
  static func respond(to request: URLRequest) throws -> (Data, URLResponse) {
    guard let url = request.url,
      let response = Self.fixture(for: request),
      let reply = HTTPURLResponse(
        url: url, statusCode: response.0,
        httpVersion: "HTTP/1.1", headerFields: nil)
    else {
      throw URLError(.unsupportedURL)
    }
    return (response.1, reply)
  }

  private static func fixture(for request: URLRequest) -> (Int, Data)? {
    guard let url = request.url,
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    else { return nil }
    let authorization = request.value(forHTTPHeaderField: "Authorization")
    let referer = request.value(forHTTPHeaderField: "Referer")
    let signed =
      authorization == "Bearer fake-token"
      && request.value(forHTTPHeaderField: "X-Client-Hash") == "hash"
    let body = request.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
    func success(_ json: String) -> (Int, Data) { (200, Data(json.utf8)) }
    func query(_ name: String) -> String? {
      components.queryItems?.first { $0.name == name }?.value
    }

    switch (components.host, components.percentEncodedPath) {
    case ("app-api.pixiv.net", "/v1/walkthrough/illusts") where authorization == nil:
      return success(
        """
        {"illusts":[\(artwork),
          {"id":18,"title":"Restricted","x_restrict":1,
           "image_urls":{"medium":"https://i.pximg.net/restricted.jpg"}},
          {"id":19,"title":"Invalid image","x_restrict":0,
           "image_urls":{"medium":"https://example.org/invalid.jpg"}}],
         "next_url":"https://example.org/v1/walkthrough/illusts?offset=30"}
        """)
    case ("app-api.pixiv.net", "/v1/search/illust") where signed && query("word") == "paged scenery":
      switch query("offset") {
      case "30":
        return success(
          """
          {"illusts":[{"id":29,"title":"Muted lake fixture","x_restrict":1,"image_urls":{"medium":"https://i.pximg.net/lake.jpg"},"tags":[{"name":"hidden scenic tag"}]}],
           "next_url":"https://app-api.pixiv.net/v1/search/illust?word=paged%20scenery&offset=60"}
          """)
      case "60":
        return success(#"{"illusts":[{"id":28,"title":"Lake fixture","x_restrict":1,"image_urls":{"medium":"https://i.pximg.net/lake.jpg"}}],"next_url":null}"#)
      default:
        return success(
          """
          {"illusts":[\(artwork)],"next_url":"https://app-api.pixiv.net/v1/search/illust?word=paged%20scenery&offset=30"}
          """)
      }
    case ("app-api.pixiv.net", "/v1/search/illust") where signed && query("word") == "empty horizon":
      let offset = query("offset").flatMap(Int.init) ?? 0
      if offset == 120 { return success(#"{"illusts":[],"next_url":null}"#) }
      return success(
        """
        {"illusts":[\(artwork)],"next_url":"https://app-api.pixiv.net/v1/search/illust?word=empty%20horizon&offset=\(offset + 30)"}
        """)
    case ("app-api.pixiv.net", "/v1/search/illust") where signed && query("word") == "scenery":
      if query("offset") == "30" {
        return success(#"{"illusts":[{"id":28,"title":"Lake fixture","x_restrict":1,"image_urls":{"medium":"https://i.pximg.net/lake.jpg"}}],"next_url":null}"#)
      }
      return success(
        """
        {"illusts":[\(artwork),
         {"id":18,"title":"Mountain fixture","x_restrict":1,"image_urls":{"medium":"https://i.pximg.net/scenery.jpg"}},
         {"id":19,"title":"Missing rating","image_urls":{"medium":"https://i.pximg.net/no-rating.jpg"}},
         {"id":20,"title":"Other rating","x_restrict":2,"image_urls":{"medium":"https://i.pximg.net/other-rating.jpg"}},
         {"id":21,"title":"Not visible","x_restrict":1,"visible":false,"image_urls":{"medium":"https://i.pximg.net/hidden.jpg"}},
         {"id":22,"title":"Not approved image URL","x_restrict":1,"image_urls":{"medium":"https://example.org/image.jpg"}}],
         "next_url":"https://app-api.pixiv.net/v1/search/illust?word=scenery&offset=30"}
        """)
    case ("app-api.pixiv.net", "/v1/illust/detail") where signed && query("illust_id") == "18":
      return success(#"{"illust":{"id":18,"title":"Mountain fixture","x_restrict":1,"image_urls":{"medium":"https://i.pximg.net/scenery.jpg"}}}"#)
    case ("app-api.pixiv.net", "/v1/illust/detail") where signed && query("illust_id") == "20":
      return success(#"{"illust":{"id":20,"title":"Other rating","x_restrict":2,"image_urls":{"medium":"https://i.pximg.net/other-rating.jpg"}}}"#)
    case ("app-api.pixiv.net", "/v1/illust/ranking") where signed && query("mode") == "day_r18":
      if query("offset") == "30" {
        return success(#"{"illusts":[],"next_url":null}"#)
      }
      return success(
        """
        {"illusts":[\(artwork),
           {"id":18,"title":"Restricted fixture","x_restrict":1,
            "image_urls":{"medium":"https://i.pximg.net/fixture.jpg"}},
           {"id":20,"title":"Other rating","x_restrict":2,
            "image_urls":{"medium":"https://i.pximg.net/other.jpg"}}],
         "next_url":"https://app-api.pixiv.net/v1/illust/ranking?mode=day_r18&offset=30"}
        """)
    case ("app-api.pixiv.net", "/v1/illust/ranking") where signed && query("mode") == "week":
      if query("offset") == "30" {
        return success(#"{"illusts":[],"next_url":null}"#)
      }
      return success(
        """
        {"illusts":[\(artwork)],
         "next_url":"https://app-api.pixiv.net/v1/illust/ranking?mode=week&offset=30"}
        """)
    case ("www.pixiv.net", "/ajax/search/artworks/%E7%8C%AB%2F%E7%8A%AC%20%2B%20%26")
    where query("word") == "猫/犬 + &" && query("mode") == "safe":
      return success(
        """
        {"error":false,"body":{"illustManga":{"total":61,"data":[
           {"id":"921","title":"Flowers","userName":"Artist","xRestrict":0,
            "url":"https://i.pximg.net/thumb.jpg"}
        ]}}}
        """)
    case ("www.pixiv.net", "/ranking.php") where query("mode") == "daily":
      return success(
        """
        {"contents":[{"illust_id":17,"title":"An illustration","user_name":"Artist",
                      "illust_page_count":"2","url":"https://i.pximg.net/thumb.jpg"}],
         "next":false}
        """)
    case ("www.pixiv.net", "/ajax/illust/17") where authorization == nil:
      return success(
        """
        {"error":false,"body":{"illustTitle":"An illustration","userName":"Artist",
         "xRestrict":0,"pageCount":2,"urls":{"regular":"https://i.pximg.net/first.jpg"},
         "tags":{"tags":[{"tag":"flowers"}]}}}
        """)
    case ("www.pixiv.net", "/ajax/illust/17/pages") where authorization == nil:
      return success(
        """
        {"error":false,"body":[
         {"width":900,"urls":{"regular":"https://i.pximg.net/first-preview.jpg"}},
         {"width":950,"urls":{"regular":"https://i.pximg.net/second-preview.jpg",
                               "original":"https://i.pximg.net/second.jpg"}}
        ]}
        """)
    case ("i.pximg.net", "/thumb.jpg")
    where referer == "https://www.pixiv.net/" && authorization == nil:
      return (200, Data([1, 2, 3]))
    case ("app-api.pixiv.net", "/v1/user/bookmarks/illust") where signed:
      return (400, Data(#"{"error":{"message":"Error occurred at the OAuth process"}}"#.utf8))
    case ("app-api.pixiv.net", "/v1/user/me/state")
    where authorization == "Bearer verified-self" && request.httpMethod == "GET"
      && request.value(forHTTPHeaderField: "X-Client-Time") == "time":
      return success(#"{"profile":{"user_id":"42","name":"Member"}}"#)
    case ("app-api.pixiv.net", "/v2/illust/bookmark/add")
    where signed && request.httpMethod == "POST" && body == "illust_id=17&restrict=private":
      return success("{}")
    case ("app-api.pixiv.net", "/v1/illust/bookmark/delete")
    where signed && request.httpMethod == "POST" && body == "illust_id=17":
      return success("{}")
    case ("oauth.secure.pixiv.net", "/auth/token")
    where authorization == nil && request.httpMethod == "POST":
      if body.contains("grant_type=authorization_code")
        && body.contains("client_secret=fake%20%2B%20secret") && body.contains("code=a%2Bb")
      {
        return success(
          #"{"access_token":"a","refresh_token":"r","user":{"id":"42","name":"Member"}}"#)
      }
      if body.contains("refresh_token=valid") {
        return success(#"{"access_token":"renewed","refresh_token":"rotated"}"#)
      }
      if body.contains("refresh_token=revoked") {
        return (400, Data(#"{"message":"Refresh token revoked"}"#.utf8))
      }
      if body.contains("refresh_token=wrong-client") {
        return (401, Data(#"{"error":"invalid_client"}"#.utf8))
      }
      if body.contains("refresh_token=older-export") {
        return (400, Data(#"{"errors":{"system":{"message":"Error Message: invalid_grant"}}}"#.utf8))
      }
      if body.contains("refresh_token=wrapped") {
        return success(#"{"response":{"access_token":"new","refresh_token":"rotated-wrapped","expires_in":600,"user":{"id":"42"}}}"#)
      }
      if body.contains("refresh_token=self-profile") {
        return success(#"{"response":{"access_token":"verified-self","refresh_token":"rotated-self"}}"#)
      }
      return nil
    default:
      return nil
    }
  }

  private static let artwork = """
    {"id":17,"title":"An illustration","user":{"name":"Artist"},
     "visible":true,"x_restrict":0,"page_count":2,
     "image_urls":{"square_medium":"https://i.pximg.net/thumb.jpg"},
     "meta_pages":[
       {"image_urls":{"large":"https://i.pximg.net/first-preview.jpg"}},
       {"image_urls":{"large":"https://i.pximg.net/second-preview.jpg",
                      "original":"https://i.pximg.net/second.jpg"}}
     ]}
    """
}
