#if canImport(CryptoKit)
import CryptoKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
@testable import PixShaftCore

// Deterministic fixture from Android QrLoginCryptoAndCodeTest, also checked
// independently with Python cryptography. Both private scalars are test-only.
private let qrChallenge = """
  {"sessionId":"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef","pinCode":"0012-3456",
   "pollSecret":"abcdefghijklmnopqrstuvwxyz0123456789","serverTime":10000,
   "expiresAt":130000,"pollIntervalMs":300}
  """
private let qrApproval = """
  {"status":"approved","scanner":{"uid":123456},"payload":{
    "scannerPublicKey":"BNZak5d8qj0bCBhS_1ennkZfFmBXcwS66tUF3TpIWJzzUBheiVNy32Ih6joTdVfkc_3bZ1XwW9UHw8Uz_OnJEoU",
    "iv":"AAECAwQFBgcICQoL","tag":"IYs3D4xacHOIadzmtb_HIQ",
    "ciphertext":"W2tW-82aJJwSdARtw3iSnRwGB0_iGYg4lJ_B6Q5ruXrbI68VBey2Ksf4Htz3GHsseB1buNKeftztVeerQWpqqveyEL0SR9U2zNdSUfQrCkvgB_csOUs2icBTMU_XMcFKbDu4jGgvt4lR-gubQ-t9T1UeEGgwgdGqD-N2pMLvmkxSYbmX_hZv-NN5jpxJfRkfRLcPYmekBdcMWR1GEnlXai33KbqgC7bi6tk2DrsH0d3fdQmSULUlSmF1G3GmVAf01hE7H41i7prZgmr8wvcurlIg9N9llUOcPa2T3zz3k6kLCskxZLwSq7jUCy9Ys1fRUEZcfmAzZgKNTTyhqgCVLrwYj2QeqUBtgjIWFR68CbdHIIVeQrJJ5uZi16hYXACmmTks2CYhjPI-ceyOHgDBx-HKjwICh1GdIZFqPZiMMo00Q8rCl-QnYtELLNgi4YmAg0wpKsYM8r5PBh4-iIY62IwHh-TqNcqETGKtbbHJ6wXpMyCW73tVivc"}}
  """

private actor QRTestServer {
  private let challenge: String
  private var messages: [String]
  private(set) var cancellations = 0

  init(challenge: String = qrChallenge, messages: [String] = []) {
    self.challenge = challenge
    self.messages = messages
  }

  private func reply(to request: URLRequest) throws -> (Data, URLResponse) {
    let url = try #require(request.url)
    #expect(url.host == "example.org")
    #expect(url.query == nil)
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(request.value(forHTTPHeaderField: "Cache-Control") == "no-store")
    let body = try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
    let reply: String
    if url.path == "/api/v2/auth/qr/create" {
      #expect(body == [
        "platform": "ios", "deviceName": "iPhone", "appVersion": "1",
        "targetPublicKey": "BAIX5hfwtkQ5KCePlpmeaaI6TywVK99tbN9m5bgCgtTtGUp968uXcS0t2jyoWqh2Wlb0X8dYWZZS8ol8ZTBuV5Q"
      ])
      reply = challenge
    } else {
      #expect(body == ["sessionId": "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef",
                       "pollSecret": "abcdefghijklmnopqrstuvwxyz0123456789"])
      if url.path == "/api/v2/auth/qr/cancel" {
        cancellations += 1
        reply = #"{"ok":true}"#
      } else {
        #expect(url.path == "/api/v2/auth/qr/poll")
        guard !messages.isEmpty else { throw ShaftQRLogin.Failure.invalidResponse }
        reply = messages.removeFirst()
      }
    }
    return (Data(reply.utf8), try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
  }

  nonisolated func create(signingKey: String = "") async throws -> ShaftQRLogin.Session {
    let client = PixivClient { request in
      let data = try #require(request.httpBody)
      let signature = request.value(forHTTPHeaderField: "X-Shaft-Sign")
      if signingKey.isEmpty {
        #expect(signature == nil)
      } else {
        let mac = HMAC<SHA256>.authenticationCode(for: data, using: SymmetricKey(data: Data(signingKey.utf8)))
        #expect(signature == mac.map { String(format: "%02x", $0) }.joined())
      }
      return try await self.reply(to: request)
    }
    let login = try #require(ShaftQRLogin(endpoint: "https://example.org/api/", signingKey: signingKey, client: client))
    return try await login.create(deviceName: "iPhone", appVersion: "1",
                                  key: P256.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: 0x11, count: 32)))
  }
}

@Test func qrLoginDecryptsAndroidApprovalAndConsumesItOnce() async throws {
  let scanned = """
    {"status":"scanned","scanner":{"uid":123456,"name":"Alice","deviceName":"Pixel 9"},
     "expiresAt":33000,"serverTime":3000}
    """
  let session = try await QRTestServer(messages: [#"{"status":"pending"}"#, scanned, qrApproval]).create()
  #expect(session.pinCode == "00123456")
  #expect(session.qrText == "shaft-qr-login:1/ABCDEFGHIJKLMNOPQRSTUVWXYZabcdef/K60P1hDZnq5EPpMqJhQryh5fqZW0UYRSgn547x8xf_A")
  #expect(session.pollInterval == .milliseconds(800))
  guard case .pending = try await session.poll(),
        case .scanned(123456, "Alice", "Pixel 9") = try await session.poll()
  else { Issue.record("Expected a pending login followed by a scan"); return }
  let remaining = await session.remainingSeconds
  #expect((1...30).contains(remaining))
  guard case .approved(let account) = try await session.poll() else {
    Issue.record("Missing authenticated approval")
    return
  }
  #expect(account.user?.id == 123456)
  #expect(account.user?.name == "Alice")
  #expect(account.refreshToken == "rt_456")
  guard case .expired = try await session.poll() else { Issue.record("Approval was reused"); return }
}

@Test func qrLoginRejectsTamperingAndIdentityChanges() async throws {
  let malformed = qrApproval.replacingOccurrences(of: "IYs3D", with: "JYs3D")
  let tampered = try await QRTestServer(messages: [malformed]).create()
  await #expect(throws: ShaftQRLogin.Failure.decryptFailed) { try await tampered.poll() }
  let mismatch = qrApproval.replacingOccurrences(of: "123456", with: "999999")
  let unverified = try await QRTestServer(messages: [mismatch]).create()
  await #expect(throws: ShaftQRLogin.Failure.identityMismatch) { try await unverified.poll() }
  let changed = try await QRTestServer(messages: [
    #"{"status":"scanned","scanner":{"uid":999}}"#, qrApproval
  ]).create()
  _ = try await changed.poll()
  await #expect(throws: ShaftQRLogin.Failure.identityMismatch) { try await changed.poll() }
}

@Test func qrLoginChecksChallengesAndInvalidatesCancelledSessions() async throws {
  #expect(ShaftQRLogin(endpoint: "http://example.org/") == nil)
  #expect(ShaftQRLogin(endpoint: "https://user@example.org/") == nil)
  let invalid = qrChallenge.replacingOccurrences(of: "0012-3456", with: "0001234x")
  await #expect(throws: ShaftQRLogin.Failure.invalidResponse) { try await QRTestServer(challenge: invalid).create() }
  let expired = qrChallenge.replacingOccurrences(of: "130000", with: "9999")
  await #expect(throws: ShaftQRLogin.Failure.expired) { try await QRTestServer(challenge: expired).create() }
  let server = QRTestServer(messages: [qrApproval])
  let session = try await server.create(signingKey: "test-only-key")
  await session.cancel()
  await session.cancel()
  #expect(await server.cancellations == 1)
  #expect(await session.remainingSeconds == 0)
  guard case .expired = try await session.poll() else { Issue.record("Cancelled login was accepted"); return }
}
#endif
