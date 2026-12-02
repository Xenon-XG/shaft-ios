import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func plazaSupportsTimelineAuthorAndReplyPagingWithScopedCursors() async throws {
  let transport = PixivClient { request in
    let url = try #require(request.url)
    #expect(request.httpMethod == "GET")
    #expect(url.path == "/compat/v1/plaza/posts")
    #expect(url.host == "plaza.example.test")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer plaza-fixture")
    let query = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
    #expect(query.contains(URLQueryItem(name: "limit", value: "20")))
    let json: String
    if query.contains(URLQueryItem(name: "before", value: "10")) {
      json = #"{"items":[],"nextBefore":10}"#
    } else if query.contains(URLQueryItem(name: "replyTo", value: "28")) {
      json = #"{"items":[\#(plazaPost(id: 29, replyTo: "28")),\#(plazaPost(id: 30, replyTo: "11"))]}"#
    } else {
      if query.contains(where: { $0.name == "author" }) {
        #expect(query.contains(URLQueryItem(name: "author", value: "3")))
      }
      json = #"{"items":[\#(plazaPost(id: 28)),\#(plazaPost(id: 18, author: 4))],"nextBefore":10}"#
    }
    return (Data(json.utf8), try plazaResponse(url))
  }
  let plaza = try plazaClient(transport)
  let first = try await plaza.page(.timeline)
  #expect(first.items.map(\.id) == [28, 18])
  #expect(first.items.first?.linkedWork == .artwork(4))
  #expect(first.items.first?.date == Date(timeIntervalSince1970: 1234.567))
  let cursor = try #require(first.next)
  #expect(try await plaza.page(.timeline, cursor: cursor).next == nil)
  #expect(try await plaza.page(.author(3)).items.map(\.id) == [28])
  #expect(try await plaza.page(.replies(28)).items.map(\.id) == [29])
  await #expect(throws: ShaftPlaza.Failure.invalidRequest) {
    try await plaza.page(.author(3), cursor: cursor)
  }
  let otherConnection = try plazaClient(transport)
  await #expect(throws: ShaftPlaza.Failure.invalidRequest) {
    try await otherConnection.page(.timeline, cursor: cursor)
  }
}

@Test func plazaReadsPostAndUsesIdempotentLikeEndpoints() async throws {
  let plaza = try plazaClient(PixivClient { request in
    let url = try #require(request.url)
    let json: String
    switch (request.httpMethod, url.path) {
    case ("GET", "/compat/v1/plaza/posts/28"): json = plazaPost(id: 28)
    case ("PUT", "/compat/v1/plaza/posts/28/like"): json = plazaPost(id: 28, liked: true)
    case ("DELETE", "/compat/v1/plaza/posts/28/like"): json = plazaPost(id: 28)
    case ("GET", "/compat/v1/plaza/posts/30"): json = plazaPost(id: 28)
    default: throw URLError(.unsupportedURL)
    }
    return (Data(json.utf8), try plazaResponse(url))
  })
  #expect(try await plaza.post(28).id == 28)
  #expect(try await plaza.setLiked(true, post: 28).liked)
  #expect(try await !plaza.setLiked(false, post: 28).liked)
  await #expect(throws: ShaftPlaza.Failure.incompatibleResponse) { try await plaza.post(30) }
  await #expect(throws: ShaftPlaza.Failure.invalidRequest) { try await plaza.post(0) }
}

@Test func plazaMediaUsesCurrentPreviewAndSendsNoAccountCredentials() async throws {
  let valid = try JSONDecoder().decode(ShaftPlazaImage.self, from: Data(#"""
    {"mediaId":"first","contentType":"image/jpeg","url":"https://cdn.example.test/original?sig=abc",
     "expiresAt":4600000000000,"resourceList":[
       {"type":"medium","url":"https://cdn.example.test/thumbnail?sig=def","expiresAt":4600000000000}]}
    """#.utf8))
  let transport = PixivClient { request in
    let url = try #require(request.url)
    #expect(url.absoluteString == "https://cdn.example.test/thumbnail?sig=def")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
    #expect(request.value(forHTTPHeaderField: "X-Pixshaft-Auth-Version") == nil)
    #expect(!request.httpShouldHandleCookies)
    return (Data([1, 2, 3]), try plazaResponse(url, type: "image/jpeg"))
  }
  #expect(try await ShaftPlaza.attachment(valid, transport: transport) == Data([1, 2, 3]))
  let invalid = try JSONDecoder().decode(ShaftPlazaImage.self, from: Data(#"""
    {"mediaId":"second","contentType":"image/png","url":"https://cdn.example.test/past",
     "expiresAt":1,"resourceList":[{"type":"medium","url":"http://cdn.example.test/plain","expiresAt":4600000000000}]}
    """#.utf8))
  await #expect(throws: ShaftPlaza.Failure.invalidRequest) { try await ShaftPlaza.attachment(invalid, transport: transport) }
  await #expect(throws: ShaftPlaza.Failure.incompatibleResponse) {
    try await ShaftPlaza.attachment(valid, transport: PixivClient { _ in
      let other = try #require(URL(string: "https://other.example.test/redirected"))
      return (Data([1, 2, 3]), try plazaResponse(other, type: "image/jpeg"))
    })
  }
}

private func plazaClient(_ transport: PixivClient) throws -> ShaftPlaza {
  let credential = try #require(ShaftServiceCredential(accessToken: "plaza-fixture"))
  return try ShaftPlaza(session: #require(ShaftServiceSession(
    endpoint: "https://plaza.example.test/compat", accountID: 3, credential: credential, transport: transport)))
}

private func plazaResponse(_ url: URL, type: String = "application/json") throws -> HTTPURLResponse {
  try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": type]))
}

private func plazaPost(id: Int64, author: Int64 = 3, replyTo: String = "null", liked: Bool = false) -> String {
  #"""
    {"id":\#(id),"uid":\#(author),"displayName":"Artist","text":"Hello","createdAt":1234567,"replyTo":\#(replyTo),
     "likeCount":\#(liked ? 1 : 0),"replyCount":2,"liked":\#(liked),"objectId":4,"objectType":"manga","images":[]}
    """#
}

@Test func plazaReportsWithTheOriginalWireReasonsAndReturnsAReceipt() async throws {
  let plaza = try plazaClient(PixivClient { request in
    let url = try #require(request.url)
    #expect(request.httpMethod == "POST")
    #expect(url.path == "/compat/v1/plaza/posts/28/reports")
    let data = try #require(request.httpBody)
    let report = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(report["targetType"] as? String == "user")
    #expect(report["reason"] as? String == "child_safety")
    #expect(report["details"] as? String == "Evidence")
    #expect(report["mediaIds"] as? [String] == [])
    return (Data(#"{"id":12,"status":"pending","duplicate":true}"#.utf8), try plazaResponse(url))
  })
  let receipt = try await plaza.report(post: 28, target: .user, reason: .childSafety, details: " Evidence\n")
  #expect(receipt.id == 12)
  #expect(receipt.status == "pending")
  #expect(receipt.duplicate)
}

@Test func plazaBlocksAndUnblocksOnlyTheSelectedUserAndChecksAcknowledgements() async throws {
  let plaza = try plazaClient(PixivClient { request in
    let url = try #require(request.url)
    let json: String
    switch (request.httpMethod, url.path) {
    case ("GET", "/compat/v1/plaza/blocks"):
      json = #"{"items":[{"uid":8,"displayName":"A"},{"uid":8,"displayName":"A"},{"uid":3,"displayName":"Self"}]}"#
    case ("PUT", "/compat/v1/plaza/blocks/8"), ("DELETE", "/compat/v1/plaza/blocks/8"):
      json = #"{"ok":true}"#
    case ("PUT", "/compat/v1/plaza/blocks/10"):
      json = #"{"ok":false}"#
    default: throw URLError(.unsupportedURL)
    }
    return (Data(json.utf8), try plazaResponse(url))
  })
  #expect(try await plaza.blockedUsers().map(\.uid) == [8])
  try await plaza.setBlocked(true, user: 8)
  try await plaza.setBlocked(false, user: 8)
  await #expect(throws: ShaftPlaza.Failure.incompatibleResponse) {
    try await plaza.setBlocked(true, user: 10)
  }
  await #expect(throws: ShaftPlaza.Failure.invalidRequest) {
    try await plaza.setBlocked(true, user: 3)
  }
}

@Test func plazaPublishesWithPolicyAndStableRequestIDAndDeletesOnlyOwnPosts() async throws {
  let requestID = UUID()
  let plaza = try plazaClient(PixivClient { request in
    let url = try #require(request.url)
    let response: String
    switch (request.httpMethod, url.path) {
    case ("POST", "/compat/v1/plaza/posts"):
      let data = try #require(request.httpBody)
      let body = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
      #expect(body["requestId"] as? String == requestID.uuidString)
      #expect(body["policyVersion"] as? String == ShaftPlaza.policyVersion)
      #expect(body["title"] as? String == "Chapter")
      #expect(body["text"] as? String == "Hello")
      #expect(body["displayName"] as? String == "Shaft")
      #expect(body["objectType"] as? String == "manga")
      #expect(body["objectId"] as? Int64 == 4)
      #expect(body["replyTo"] as? Int64 == 22)
      #expect(body["mediaIds"] as? [String] == [])
      response = plazaPost(id: 28, replyTo: "22")
    case ("GET", "/compat/v1/plaza/posts/33"): response = plazaPost(id: 33, author: 9)
    case ("DELETE", "/compat/v1/plaza/posts/28"): response = #"{"ok":true}"#
    default: throw URLError(.unsupportedURL)
    }
    return (Data(response.utf8), try plazaResponse(url))
  })
  let draft = ShaftPlazaDraft(
    requestID: requestID, title: " Chapter ", text: "Hello\n", replyTo: 22,
    reference: .init(kind: .manga, id: 4))
  let result = try await plaza.publish(draft, displayName: "Shaft", acceptedPolicy: ShaftPlaza.policyVersion)
  #expect(result.id == 28)
  #expect(try await plaza.publish(draft, displayName: "Shaft", acceptedPolicy: ShaftPlaza.policyVersion).id == 28)
  try await plaza.delete(result)
  let stranger = try await plaza.post(33)
  await #expect(throws: ShaftPlaza.Failure.invalidRequest) { try await plaza.delete(stranger) }
  await #expect(throws: ShaftPlaza.Failure.invalidRequest) {
    try await plaza.publish(draft, displayName: "Shaft", acceptedPolicy: "unaccepted")
  }
  let long = ShaftPlazaDraft(
    requestID: UUID(), title: String(repeating: "👨‍👧", count: 41), text: "", replyTo: nil, reference: nil)
  #expect(!long.isValid)
}

@Test func plazaReactionsDistinguishStickerIDsFromPercentEncodedEmoji() async throws {
  let plaza = try plazaClient(PixivClient { request in
    let url = try #require(request.url)
    let path = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath)
    let reactions: String
    switch (request.httpMethod, path) {
    case ("PUT", "/compat/v1/plaza/posts/28/reactions/stickers/650863185465585230"):
      reactions = #"[{"emoji":"sticker:650863185465585230","count":4,"selected":true,"stickerId":650863185465585230}]"#
    case ("DELETE", "/compat/v1/plaza/posts/28/reactions/%F0%9F%A5%B3"):
      reactions = #"[]"#
    default: throw URLError(.unsupportedURL)
    }
    let post = String(plazaPost(id: 28).dropLast())
    return (Data((post + ",\"reactions\":" + reactions + "}").utf8), try plazaResponse(url))
  })
  let key = ShaftPlazaReaction.Key.sticker(650863185465585230)
  let result = try await plaza.setReaction(true, post: 28, reaction: key)
  #expect(result.postReactions.first?.id == key)
  #expect(result.postReactions.first?.count == 4)
  #expect(try await plaza.setReaction(false, post: 28, reaction: .emoji("🥳")).postReactions.isEmpty)
  await #expect(throws: ShaftPlaza.Failure.invalidRequest) {
    try await plaza.setReaction(true, post: 28, reaction: .emoji("../"))
  }
}

@Test func plazaDisplaysEmbeddedWorkPagesOnlyWhenSafeAndMatchingThePost() throws {
  let base = String(plazaPost(id: 32).dropLast())
  let extensionJSON = #"""
    {"illust":{"id":4,"title":"Story","type":"manga","x_restrict":0,"illust_ai_type":2,
      "image_urls":{"medium":"https://i.pximg.net/cover.jpg"},
      "meta_pages":[{"image_urls":{"medium":"https://i.pximg.net/page1.jpg"}},
                    {"image_urls":{"medium":"https://example.test/page2.jpg"}}]}}
    """#
  let comments = #"""
    [{"id":8,"uid":21,"displayName":"Reply","text":"Hello"},
     {"id":8,"uid":21,"displayName":"Duplicate","text":"Hello"},
     {"id":-1,"uid":21,"displayName":"Invalid","text":"Hello"}]
    """#
  func post(_ metadata: String) throws -> ShaftPlazaPost {
    try JSONDecoder().decode(
      ShaftPlazaPost.self, from: Data((base + ",\"objectExtensions\":" + metadata + ",\"commentsPreview\":" + comments + "}").utf8))
  }
  let result = try post(extensionJSON)
  #expect(result.linkedArtwork?.pages.map(\.image.absoluteString) == ["https://i.pximg.net/page1.jpg"])
  #expect(result.linkedArtwork?.isAI == true)
  #expect(result.replyPreviews.map(\.displayName) == ["Reply"])
  #expect(try post(extensionJSON.replacingOccurrences(of: #""x_restrict":0"#, with: #""x_restrict":1"#)).linkedArtwork == nil)
  #expect(try post(extensionJSON.replacingOccurrences(of: #""id":4"#, with: #""id":5"#)).linkedArtwork == nil)
  #expect(try post(#"{"illust":{"image_urls":{}}}"#).linkedArtwork == nil)
}

@Test func plazaPublishingProjectsTheWorkWithoutAccountFieldsOrUntrustedPages() async throws {
  let plaza = try plazaClient(PixivClient { request in
    let data = try #require(request.httpBody)
    let body = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let bundle = try #require(body["objectExtensions"] as? [String: Any])
    let artwork = try #require(bundle["illust"] as? [String: Any])
    let pages = try #require(artwork["meta_pages"] as? [[String: Any]])
    #expect(artwork["id"] as? Int64 == 4)
    #expect(artwork["type"] as? String == "manga")
    #expect(artwork["x_restrict"] as? Int == 0)
    #expect(artwork["caption"] == nil)
    #expect(artwork["is_bookmarked"] == nil)
    #expect(pages.count == 1)
    return (Data(plazaPost(id: 32).utf8), try plazaResponse(#require(request.url)))
  })
  let first = try #require(URL(string: "https://i.pximg.net/manga.jpg"))
  let other = try #require(URL(string: "https://invalid.example.test/other.jpg"))
  let artwork = Artwork(
    id: 4, title: "Story", creator: "Artist", thumbnail: first,
    pages: [.init(image: first, original: nil, width: 200, height: 400),
      .init(image: other, original: nil, width: nil, height: nil)],
    pageCount: 2, caption: "Unused", tags: ["manga"], isBookmarked: true,
    kind: .manga, creatorID: 9, series: nil, isAI: false)
  let draft = ShaftPlazaDraft(
    requestID: UUID(), title: "", text: "", replyTo: nil, reference: .init(kind: .manga, id: 4))
  #expect(try await plaza.publish(
    draft, displayName: "Shaft", acceptedPolicy: ShaftPlaza.policyVersion, linkedArtwork: artwork).id == 32)
}
