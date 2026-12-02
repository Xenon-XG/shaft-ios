import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func plazaUploadRecoversALostStorageReplyAndPublishesWithTheFinishedMedia() async throws {
  let bytes = Data("fixture".utf8)
  let source = try createUpload(bytes)
  defer { try? FileManager.default.removeItem(at: source.file) }
  let fixture = MediaFixture()
  let client = try uploadClient(account: 12, transport: PixivClient { request in
    let url = try #require(request.url)
    #expect(url.host == "shaft.example.test")
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture")
    let body = try #require(request.httpBody)
    let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
    switch url.path {
    case "/v1/media/upload/init":
      #expect(json["scene"] as? String == "plaza")
      #expect(json["contentType"] as? String == "image/png")
      #expect(json["size"] as? Int == bytes.count)
      return try mediaResponse(at: url, body: fixtureGrant(owner: 12))
    case "/v1/media/upload/complete":
      #expect(json["mediaId"] as? String == "fixture-media")
      #expect(json["objectKey"] as? String == "users/12/plaza/fixture")
      #expect(json["width"] as? Int == 16)
      #expect(json["height"] as? Int == 24)
      #expect(await fixture.reachedStorage)
      return try mediaResponse(at: url, body: #"""
        {"mediaId":"fixture-media","objectKey":"users/12/plaza/fixture","size":7,"contentType":"image/png","width":16,"height":24}
        """#)
    case "/v1/plaza/posts", "/v1/plaza/posts/81/reports":
      #expect(json["mediaIds"] as? [String] == ["fixture-media"])
      if url.path.hasSuffix("/reports") {
        return try mediaResponse(at: url, body: #"{"id":5,"status":"pending","duplicate":false}"#)
      }
      return try mediaResponse(at: url, body: #"""
        {"id":81,"uid":12,"displayName":"Shaft","text":"","createdAt":9,"likeCount":0,"replyCount":0,"liked":false,"images":[]}
        """#)
    default: throw URLError(.unsupportedURL)
    }
  })
  await #expect(throws: URLError.self) {
    try await client.upload(source, put: { request, file in
      #expect(await fixture.ticket != nil)
      #expect(request.url?.absoluteString == "https://storage.example.test/object?signature=fixture")
      #expect(request.httpMethod == "PUT")
      #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
      #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
      #expect(request.value(forHTTPHeaderField: "Content-Type") == "image/png")
      #expect(request.value(forHTTPHeaderField: "X-COS-Storage-Class") == "STANDARD")
      #expect(try Data(contentsOf: file) == bytes)
      await fixture.uploaded()
      throw URLError(.networkConnectionLost)
    }, remember: { await fixture.remember($0) })
  }
  let storedTicket = try #require(await fixture.ticket)
  let media = try await client.upload(source, resuming: storedTicket, put: { _, _ in
    Issue.record("An uploaded object should be completed without another storage PUT")
    throw URLError(.badServerResponse)
  }, remember: { _ in Issue.record("The original ticket should be reused") })
  #expect(media.id == "fixture-media")
  let draft = ShaftPlazaDraft(requestID: UUID(), title: "", text: "", replyTo: nil, reference: nil)
  #expect(try await client.publish(
    draft, displayName: "Shaft", acceptedPolicy: ShaftPlaza.policyVersion, attachments: [media]).id == 81)
  #expect(try await client.report(post: 81, target: .post, reason: .spam, details: "", attachments: [media]).id == 5)
  let otherClient = try uploadClient(account: 27, transport: PixivClient { _ in
    Issue.record("Media issued to another account must be rejected before sending")
    throw URLError(.unsupportedURL)
  })
  await #expect(throws: ShaftPlaza.Failure.invalidRequest) {
    try await otherClient.publish(draft, displayName: "Other", acceptedPolicy: ShaftPlaza.policyVersion, attachments: [media])
  }
}

@Test func plazaUploadRetriesOnlyMissingBytesAndRejectsForeignTicketsBeforeTransfer() async throws {
  let source = try createUpload(Data("fixture".utf8))
  defer { try? FileManager.default.removeItem(at: source.file) }
  let fixture = MediaFixture()
  let client = try uploadClient(account: 12, transport: PixivClient { request in
    let url = try #require(request.url)
    switch url.lastPathComponent {
    case "init":
      #expect(await fixture.ticket == nil)
      return try mediaResponse(at: url, body: fixtureGrant(owner: 12))
    case "complete" where await !fixture.reachedStorage:
      return try mediaResponse(at: url, status: 409, body: #"{"error":"media_not_uploaded"}"#)
    case "complete":
      return try mediaResponse(at: url, body: #"""
        {"mediaId":"fixture-media","objectKey":"users/12/plaza/fixture","size":7,"contentType":"image/png","width":16,"height":24}
        """#)
    default: throw URLError(.unsupportedURL)
    }
  })
  await #expect(throws: URLError.self) {
    try await client.upload(source, put: { _, _ in
      throw URLError(.notConnectedToInternet)
    }, remember: { await fixture.remember($0) })
  }
  let ticket = try #require(await fixture.ticket)
  let resumed = try await client.upload(source, resuming: ticket, put: { request, _ in
    await fixture.uploaded()
    return try mediaResponse(at: #require(request.url), body: "")
  }, remember: { _ in Issue.record("A valid ticket should not be replaced") })
  #expect(resumed.id == "fixture-media")

  let foreign = try uploadClient(account: 12, transport: PixivClient { request in
    try mediaResponse(at: #require(request.url), body: fixtureGrant(owner: 31))
  })
  await #expect(throws: ShaftPlaza.Failure.incompatibleResponse) {
    try await foreign.upload(source, put: { _, _ in
      Issue.record("Bytes must not be transferred using another account's object key")
      throw URLError(.badServerResponse)
    }, remember: { _ in Issue.record("A foreign upload authorization must be discarded") })
  }
}

private actor MediaFixture {
  private(set) var ticket: ShaftPlazaUploadTicket?
  private(set) var reachedStorage = false

  func remember(_ ticket: ShaftPlazaUploadTicket) { self.ticket = ticket }
  func uploaded() { reachedStorage = true }
}

private func createUpload(_ bytes: Data) throws -> ShaftPlazaUpload {
  let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  try bytes.write(to: file, options: .atomic)
  return try #require(ShaftPlazaUpload(file: file, contentType: "image/png", size: bytes.count, width: 16, height: 24))
}

private func uploadClient(account: Int64, transport: PixivClient) throws -> ShaftPlaza {
  let credential = try #require(ShaftServiceCredential(accessToken: "fixture"))
  let session = try #require(ShaftServiceSession(
    endpoint: "https://shaft.example.test", accountID: account, credential: credential, transport: transport))
  return ShaftPlaza(session: session)
}

private func fixtureGrant(owner: Int64) -> String {
  #"""
    {"mediaId":"fixture-media","objectKey":"users/\#(owner)/plaza/fixture","method":"PUT",
     "uploadUrl":"https://storage.example.test/object?signature=fixture","expiresAt":4600000000000,
     "headers":{"Content-Type":"image/png","X-COS-Storage-Class":"STANDARD"}}
    """#
}

private func mediaResponse(at url: URL, status: Int = 200, body: String) throws -> (Data, HTTPURLResponse) {
  (Data(body.utf8), try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)))
}
