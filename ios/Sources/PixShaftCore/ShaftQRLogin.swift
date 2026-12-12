#if canImport(CryptoKit)
import CryptoKit
import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Receiver for Shaft's short-lived, end-to-end encrypted QR/PIN sign-in.
public struct ShaftQRLogin: Sendable {
  public enum Outcome: Sendable {
    case pending
    case scanned(uid: Int64, name: String, deviceName: String)
    case approved(ShaftAccountImport.Account)
    case rejected
    case expired
  }

  public enum Failure: LocalizedError, Equatable {
    case invalidResponse, expired, identityMismatch, decryptFailed, rateLimited, unavailable, busy
    case http(Int)

    public var errorDescription: String? {
      switch self {
      case .invalidResponse: "登录服务返回的内容无效，请检查服务地址。"
      case .expired: "登录码已过期，请重新生成。"
      case .identityMismatch: "扫码账号与授权账号不一致，请重新生成登录码。"
      case .decryptFailed: "无法验证加密授权数据，请重新生成登录码。"
      case .rateLimited: "登录请求过于频繁，请稍后重试。"
      case .unavailable: "当前 Shaft 服务暂时无法提供扫码登录。"
      case .busy: "正在检查登录状态。"
      case .http(let code): "扫码登录请求失败（HTTP \(code)）。"
      }
    }
  }

  public let endpoint: URL
  private let client: PixivClient
  private let signingKey: Data?

  public init?(endpoint: String, signingKey: String = "", client: PixivClient = PixivClient()) {
    guard let url = ShaftServiceSession.httpsEndpoint(endpoint), signingKey.utf8.count <= 4096,
      signingKey.utf8.allSatisfy({ (33...126).contains($0) }) else { return nil }
    self.endpoint = url
    self.client = client
    self.signingKey = signingKey.isEmpty ? nil : Data(signingKey.utf8)
  }

  public func create(deviceName: String, appVersion: String) async throws -> Session {
    try await create(deviceName: deviceName, appVersion: appVersion, key: P256.KeyAgreement.PrivateKey())
  }

  func create(deviceName: String, appVersion: String, key: sending P256.KeyAgreement.PrivateKey) async throws -> Session {
    struct Create: Encodable {
      let platform = "ios"
      let deviceName: String
      let appVersion: String
      let targetPublicKey: String
    }

    let publicKey = key.publicKey.x963Representation
    let body = Create(
      deviceName: String(deviceName.prefix(64)), appVersion: String(appVersion.prefix(32)),
      targetPublicKey: Self.encode(publicKey))
    let data = try await post("create", body: body)
    guard let reply = try? JSONDecoder().decode(Created.self, from: data),
          Self.decode(reply.sessionId, count: 24) != nil,
          (32...4096).contains(reply.pollSecret.utf8.count),
          reply.pollSecret.utf8.allSatisfy({ (33...126).contains($0) })
    else { throw Failure.invalidResponse }
    let pin = reply.pinCode.filter { $0 != "-" && $0 != " " }
    guard pin.utf8.count == 8, pin.utf8.allSatisfy({ (48...57).contains($0) }) else {
      throw Failure.invalidResponse
    }
    let ttl = min(300, max(1, reply.ttlSeconds ?? 120))
    let remaining = try Self.lifetime(expiresAt: reply.expiresAt, serverTime: reply.serverTime)
      ?? .seconds(ttl)
    let session = Session(
      login: self, request: Poll(sessionId: reply.sessionId, pollSecret: reply.pollSecret),
      key: key, qrText: "shaft-qr-login:1/\(reply.sessionId)/\(Self.encode(Data(SHA256.hash(data: publicKey))))",
      pinCode: pin, lifetime: remaining,
      pollInterval: .milliseconds(min(5_000, max(800, reply.pollIntervalMs ?? 2_000))))
    if Task.isCancelled {
      await session.cancel()
      throw CancellationError()
    }
    return session
  }

  public actor Session {
    public nonisolated let qrText: String
    public nonisolated let pinCode: String
    public nonisolated let pollInterval: Duration
    private let login: ShaftQRLogin
    private var request: Poll?
    private var key: P256.KeyAgreement.PrivateKey?
    private var deadline: ContinuousClock.Instant
    private let maximumDeadline: ContinuousClock.Instant
    private var scannerID: Int64?
    private var polling = false

    fileprivate init(
      login: ShaftQRLogin, request: Poll, key: P256.KeyAgreement.PrivateKey,
      qrText: String, pinCode: String, lifetime: Duration, pollInterval: Duration
    ) {
      self.login = login
      self.request = request
      self.key = key
      self.qrText = qrText
      self.pinCode = pinCode
      self.pollInterval = pollInterval
      let now = ContinuousClock.now
      deadline = now + lifetime
      maximumDeadline = now + .seconds(300)
    }

    public var remainingSeconds: Int {
      guard request != nil else { return 0 }
      let time = ContinuousClock.now.duration(to: deadline).components
      return max(0, Int(time.seconds) + (time.attoseconds > 0 ? 1 : 0))
    }

    public func cancel() async {
      guard let request else { return }
      finish()
      // The view's polling task may already have been cancelled when it dismisses.
      await Task { [login] in _ = try? await login.post("cancel", body: request) }.value
    }

    public func poll() async throws -> Outcome {
      guard !polling else { throw Failure.busy }
      guard let request, deadline > .now else { finish(); return .expired }
      polling = true
      defer { polling = false }
      let data: Data
      do {
        data = try await login.post("poll", body: request)
      } catch Failure.expired {
        finish()
        return .expired
      }
      try Task.checkCancellation()
      // Cancellation can interleave with the network call. Never accept a late approval.
      guard let key, deadline > .now else { finish(); return .expired }
      do {
        guard let reply = try? JSONDecoder().decode(Polled.self, from: data) else {
          throw Failure.invalidResponse
        }
        switch reply.status {
        case "pending":
          guard scannerID == nil, reply.payload == nil, reply.scanner == nil else { throw Failure.invalidResponse }
          return .pending
        case "scanned", "approved":
          guard let scanner = reply.scanner, scanner.uid > 0, scannerID == nil || scannerID == scanner.uid
          else { throw Failure.identityMismatch }
          let remaining = try ShaftQRLogin.lifetime(expiresAt: reply.expiresAt, serverTime: reply.serverTime)
          if reply.status == "scanned" {
            guard reply.payload == nil else { throw Failure.invalidResponse }
            if let remaining { deadline = min(.now + remaining, maximumDeadline) }
            scannerID = scanner.uid
            return .scanned(uid: scanner.uid, name: scanner.name ?? "", deviceName: scanner.deviceName ?? "")
          }
          guard let encrypted = reply.payload else { throw Failure.invalidResponse }
          finish()
          return .approved(try encrypted.open(using: key, sessionID: request.sessionId, scannerID: scanner.uid))
        case "rejected":
          finish()
          return .rejected
        case "expired", "cancelled", "canceled":
          finish()
          return .expired
        default: throw Failure.invalidResponse
        }
      } catch Failure.expired {
        finish()
        return .expired
      } catch {
        finish()
        throw error
      }
    }

    private func finish() {
      key = nil
      request = nil
    }
  }

  private struct Created: Decodable {
    let sessionId: String
    let pinCode: String
    let pollSecret: String
    let expiresAt: Int64?
    let serverTime: Int64?
    let ttlSeconds: Int?
    let pollIntervalMs: Int?
  }

  fileprivate struct Poll: Encodable, Sendable {
    let sessionId: String
    let pollSecret: String
  }

  private struct Polled: Decodable {
    struct Scanner: Decodable {
      let uid: Int64
      let name: String?
      let deviceName: String?
    }
    let status: String
    let scanner: Scanner?
    let payload: Encrypted?
    let expiresAt: Int64?
    let serverTime: Int64?
  }

  private static func lifetime(expiresAt: Int64?, serverTime: Int64?) throws -> Duration? {
    guard let serverTime, serverTime > 0, let expiresAt else { return nil }
    guard expiresAt > serverTime else { throw Failure.expired }
    return .milliseconds(min(300_000, expiresAt - serverTime))
  }

  private func post(_ action: String, body: some Encodable) async throws -> Data {
    var request = URLRequest(url: endpoint.appending(path: "v2/auth/qr/\(action)"))
    request.httpMethod = "POST"
    request.httpShouldHandleCookies = false
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
    let encoded = try JSONEncoder().encode(body)
    request.httpBody = encoded
    if let signingKey {
      let signature = HMAC<SHA256>.authenticationCode(for: encoded, using: SymmetricKey(data: signingKey))
        .map { String(format: "%02x", $0) }.joined()
      request.setValue(signature, forHTTPHeaderField: "X-Shaft-Sign")
    }
    let (data, response) = try await client.httpResponse(for: request)
    guard response.url == request.url, data.count <= 65_536 else { throw Failure.invalidResponse }
    switch response.statusCode {
    case 200..<300: return data
    case 404, 409, 410:
      if action == "poll" { throw Failure.expired }
      throw Failure.http(response.statusCode)
    case 429: throw Failure.rateLimited
    case 501, 503: throw Failure.unavailable
    default: throw Failure.http(response.statusCode)
    }
  }

  private struct Encrypted: Decodable {
    let scannerPublicKey: String
    let ciphertext: String
    let iv: String
    let tag: String

    private struct Payload: Decodable {
      struct Account: Codable {
        let access_token: String
        let refresh_token: String
        let expires_in: Int
        let token_type: String
        let scope: String
        let user: PixivTokens.User
      }
      let v: Int
      let account: Account
    }

    func open(using key: P256.KeyAgreement.PrivateKey, sessionID: String, scannerID: Int64) throws
      -> ShaftAccountImport.Account
    {
      guard let scanner = decode(scannerPublicKey, count: 65), scanner.first == 4,
            let nonce = decode(iv, count: 12), let tag = decode(tag, count: 16),
            let ciphertext = decode(ciphertext), !ciphertext.isEmpty else { throw Failure.decryptFailed }
      do {
        let peer = try P256.KeyAgreement.PublicKey(x963Representation: scanner)
        let secret = try key.sharedSecretFromKeyAgreement(with: peer)
        let aad = Data("shaft-qr-login:1:\(sessionID)".utf8)
        let info = Data("shaft-qr-login:1:payload:".utf8) + key.publicKey.x963Representation + scanner
        let aesKey = secret.hkdfDerivedSymmetricKey(
          using: SHA256.self, salt: Data(SHA256.hash(data: aad)), sharedInfo: info, outputByteCount: 32)
        let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
        let plaintext = try AES.GCM.open(box, using: aesKey, authenticating: aad)
        let payload = try JSONDecoder().decode(Payload.self, from: plaintext)
        let account = payload.account
        guard payload.v == 1, account.expires_in >= 0, account.token_type.lowercased() == "bearer",
              !account.access_token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { throw Failure.decryptFailed }
        guard account.user.id == scannerID else { throw Failure.identityMismatch }
        let imported = try ShaftAccountImport.read(JSONEncoder().encode(account), allowingToken: false)
        guard let result = imported.first, result.user?.id == scannerID else { throw Failure.identityMismatch }
        return result
      } catch let error as Failure {
        throw error
      } catch {
        throw Failure.decryptFailed
      }
    }
  }

  private static func encode(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
  }

  private static func decode(_ text: String, count: Int? = nil) -> Data? {
    let prefix = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    let padded = prefix + String(repeating: "=", count: (4 - prefix.utf8.count % 4) % 4)
    guard let data = Data(base64Encoded: padded), count == nil || data.count == count, encode(data) == text
    else { return nil }
    return data
  }
}
#endif
