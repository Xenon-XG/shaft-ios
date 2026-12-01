import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func shaftSessionRefreshesOnceForConcurrentRejectionsAndPersistsBeforeReplay() async throws {
  let ledger = RenewalLedger()
  let server = RenewalServer(ledger: ledger)
  let credential = try ShaftServiceCredential.importSession(
    renewalEnvelope(generation: 1), accountID: 12)
  let session = try #require(ShaftServiceSession(
    endpoint: "https://service.example.test/proxy", accountID: 12, credential: credential,
    transport: PixivClient(transport: server.respond), persist: ledger.save))
  let history = ShaftCloudHistory(session: session)
  async let artists = history.page(.init(kind: .artist))
  async let novels = history.page(.init(kind: .novel))
  _ = try await (artists, novels)
  #expect(await server.attempts.count == 1)
  #expect(await server.freshRequests == 2)
  #expect(ledger.writes == 2)
}

@Test func shaftSessionReusesTheDurableIdempotencyKeyAfterAResponseIsLost() async throws {
  let ledger = RenewalLedger()
  let server = RenewalServer(ledger: ledger, loseFirstRefresh: true)
  let input = try ShaftServiceCredential.importSession(
    renewalEnvelope(generation: 1, expiresIn: -600), accountID: 12)
  let transport = PixivClient(transport: server.respond)
  let first = try #require(ShaftServiceSession(
    endpoint: "https://service.example.test/proxy", accountID: 12, credential: input,
    transport: transport, persist: ledger.save))
  await #expect(throws: URLError.self) {
    try await ShaftCloudHistory(session: first).page(.init(kind: .artist))
  }
  #expect(ledger.writes == 1)
  let stored = try #require(ledger.data)
  let recovered = try JSONDecoder().decode(ShaftServiceCredential.self, from: stored)
  let restarted = try #require(ShaftServiceSession(
    endpoint: "https://service.example.test/proxy", accountID: 12, credential: recovered,
    transport: transport, persist: ledger.save))
  _ = try await ShaftCloudHistory(session: restarted).page(.init(kind: .artist))
  let attempts = await server.attempts
  #expect(attempts.count == 2)
  #expect(Set(attempts).count == 1)
  #expect(ledger.writes == 2)
}

@Test func shaftSessionRejectsAnEnvelopeOrRotationForAnotherAccount() async throws {
  let wrong = renewalEnvelope(accountID: 99, generation: 1)
  #expect(throws: ShaftServiceSession.Failure.incompatibleResponse) {
    try ShaftServiceCredential.importSession(wrong, accountID: 12)
  }
  let ledger = RenewalLedger()
  let server = RenewalServer(ledger: ledger, rotatedAccount: 99)
  let input = try ShaftServiceCredential.importSession(renewalEnvelope(generation: 1), accountID: 12)
  let session = try #require(ShaftServiceSession(
    endpoint: "https://service.example.test/proxy", accountID: 12, credential: input,
    transport: PixivClient(transport: server.respond), persist: ledger.save))
  await #expect(throws: ShaftServiceSession.Failure.incompatibleResponse) {
    try await ShaftCloudHistory(session: session).page(.init(kind: .novel))
  }
  #expect(ledger.writes == 1)
  #expect(await server.freshRequests == 0)
}

@Test func closingAShaftSessionDiscardsARefreshThatIsStillInFlight() async throws {
  let ledger = RenewalLedger()
  let server = RenewalServer(ledger: ledger, pauseRefresh: true)
  let input = try ShaftServiceCredential.importSession(
    renewalEnvelope(generation: 1, expiresIn: -600), accountID: 12)
  let session = try #require(ShaftServiceSession(
    endpoint: "https://service.example.test/proxy", accountID: 12, credential: input,
    transport: PixivClient(transport: server.respond), persist: ledger.save))
  let request = Task { try await ShaftCloudHistory(session: session).page(.init(kind: .artist)) }
  await server.waitForRefresh()
  await session.close()
  await server.releaseRefresh()
  await #expect(throws: CancellationError.self) { try await request.value }
  #expect(ledger.writes == 1)
  #expect(await server.freshRequests == 0)
}

@Test func shaftSessionClearsAnInvalidatedRefreshGrantAndStopsRetryingIt() async throws {
  let ledger = RenewalLedger()
  let server = RenewalServer(ledger: ledger, rejectRefresh: true)
  let input = try ShaftServiceCredential.importSession(
    renewalEnvelope(generation: 1, expiresIn: -600), accountID: 12)
  let session = try #require(ShaftServiceSession(
    endpoint: "https://service.example.test/proxy", accountID: 12, credential: input,
    transport: PixivClient(transport: server.respond), persist: ledger.save))
  let history = ShaftCloudHistory(session: session)
  for _ in 0..<2 {
    await #expect(throws: ShaftServiceSession.Failure.unauthorized) { try await history.page(.init(kind: .artist)) }
  }
  #expect(await server.attempts.count == 1)
  #expect(ledger.writes == 2)
  #expect(ledger.data == nil)
}

private final class RenewalLedger: @unchecked Sendable {
  private let lock = NSLock()
  private var value: Data?
  private var count = 0
  var data: Data? { lock.withLock { value } }
  var writes: Int { lock.withLock { count } }

  func save(_ credential: ShaftServiceCredential?) throws {
    let data = try credential.map { try JSONEncoder().encode($0) }
    lock.withLock {
      value = data
      count += 1
    }
  }
}

private actor RenewalServer {
  private let ledger: RenewalLedger
  private let loseFirstRefresh: Bool
  private let rotatedAccount: Int
  private let pauseRefresh: Bool
  private let rejectRefresh: Bool
  private var release: CheckedContinuation<Void, Never>?
  private var notification: CheckedContinuation<Void, Never>?
  private(set) var attempts: [String] = []
  private(set) var freshRequests = 0

  init(
    ledger: RenewalLedger, loseFirstRefresh: Bool = false,
    rotatedAccount: Int = 12, pauseRefresh: Bool = false, rejectRefresh: Bool = false
  ) {
    self.ledger = ledger
    self.loseFirstRefresh = loseFirstRefresh
    self.rotatedAccount = rotatedAccount
    self.pauseRefresh = pauseRefresh
    self.rejectRefresh = rejectRefresh
  }

  func waitForRefresh() async {
    guard release == nil else { return }
    await withCheckedContinuation { notification = $0 }
  }

  func releaseRefresh() {
    release?.resume()
    release = nil
  }

  func respond(_ request: URLRequest) async throws -> (Data, URLResponse) {
    let url = try #require(request.url)
    #expect(url.host == "service.example.test")
    if url.path == "/proxy/v1/auth/token" {
      #expect(request.httpMethod == "POST")
      #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
      #expect(ledger.writes >= 1)
      attempts.append(try #require(request.value(forHTTPHeaderField: "Idempotency-Key")))
      let body = try #require(request.httpBody)
      let fields = try JSONDecoder().decode([String: String].self, from: body)
      #expect(fields == ["grant_type": "refresh_token", "refresh_token": "ps_rt_sample_1", "device_id": "device-fixture"])
      if loseFirstRefresh && attempts.count == 1 { throw URLError(.networkConnectionLost) }
      if rejectRefresh {
        let body = Data(#"{"code":"invalid_grant"}"#.utf8)
        return try reply(body, url: url, status: 400)
      }
      if pauseRefresh {
        await withCheckedContinuation {
          release = $0
          notification?.resume()
          notification = nil
        }
      }
      return try reply(renewalEnvelope(accountID: rotatedAccount, generation: 2), url: url)
    }
    #expect(url.path == "/proxy/v1/history/12")
    #expect(request.value(forHTTPHeaderField: "X-Pixshaft-Auth-Version") == "2")
    switch request.value(forHTTPHeaderField: "Authorization") {
    case "Bearer ps_at_sample_1":
      return try reply(Data(), url: url, status: 401, headers: ["X-Pixshaft-Auth-Refreshable": "true"])
    case "Bearer ps_at_sample_2":
      #expect(ledger.writes == 2)
      freshRequests += 1
      return try reply(Data(#"{"uid":12,"items":[]}"#.utf8), url: url)
    default:
      throw URLError(.unsupportedURL)
    }
  }

  private func reply(
    _ data: Data, url: URL, status: Int = 200, headers: [String: String]? = nil
  ) throws -> (Data, HTTPURLResponse) {
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers))
    return (data, response)
  }
}

private func renewalEnvelope(accountID: Int = 12, generation: Int, expiresIn: Double = 600) -> Data {
  let now = Date.now.timeIntervalSince1970
  let expiration = Int64((now + expiresIn) * 1_000)
  let refreshExpiration = Int64((now + 86_400) * 1_000)
  return Data("""
    {"token_type":"Bearer","uid":\(accountID),"session_id":"session-fixture","device_id":"device-fixture",
    "generation":\(generation),"access_token":"ps_at_sample_\(generation)","access_expires_at":\(expiration),
    "refresh_token":"ps_rt_sample_\(generation)","refresh_expires_at":\(refreshExpiration)}
    """.utf8)
}
