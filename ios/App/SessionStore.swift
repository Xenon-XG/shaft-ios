import AuthenticationServices
import CryptoKit
import Foundation
import Observation
import PixShaftCore
import Security
import UIKit

@MainActor
@Observable
final class SessionStore: NSObject, ASWebAuthenticationPresentationContextProviding {
  let client = PixivClient()
  private(set) var user: PixivTokens.User?
  private(set) var revision = UUID()
  private(set) var bookmarkRevision = 0
  private(set) var seriesRevision = 0
  private(set) var followRevision = 0
  private(set) var signingIn = false
  private(set) var errorMessage: String?

  @ObservationIgnored private let configuration: PixivOAuthConfiguration?
  @ObservationIgnored private let hashSalt: String
  @ObservationIgnored private var savedSession: StoredSession?
  @ObservationIgnored private var accessToken: String?
  @ObservationIgnored private var expiration = Date.distantPast
  @ObservationIgnored private var refreshTask: Task<String, Error>?
  @ObservationIgnored private var browser: ASWebAuthenticationSession?
  @ObservationIgnored private var loginCallback: (UUID, CheckedContinuation<URL, Error>)?
  @ObservationIgnored private weak var presentationWindow: UIWindow?

  var canSignIn: Bool { configuration != nil }

  init(bundle: Bundle = .main) {
    func value(_ key: String) -> String {
      (bundle.object(forInfoDictionaryKey: key) as? String ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    hashSalt = value("PixivClientHashSalt")
    configuration =
      hashSalt.isEmpty
      ? nil
      : PixivOAuthConfiguration(
        clientID: value("PixivClientID"), clientSecret: value("PixivClientSecret")
      )
    super.init()
    if configuration != nil {
      do {
        savedSession = try StoredSession.read()
        user = savedSession?.user
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }

  func signIn() async {
    guard let configuration, !signingIn, user == nil else { return }
    signingIn = true
    errorMessage = nil
    defer { signingIn = false }
    do {
      let verifier = try Self.makeVerifier()
      let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
      let redirect = try await authorize(at: configuration.loginURL(challenge: challenge))
      guard let code = PixivOAuthConfiguration.authorizationCode(from: redirect) else {
        throw PixivError.loginRejected
      }
      let tokens = try await exchange(.code(code, verifier: verifier), using: configuration)
      guard let profile = tokens.user, profile.id > 0 else { throw PixivError.unexpectedResponse }
      try save(tokens, user: profile)
      revision = UUID()
    } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
      return
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  func signOut() {
    do {
      try StoredSession.remove()
      refreshTask?.cancel()
      refreshTask = nil
      accessToken = nil
      savedSession = nil
      user = nil
      revision = UUID()
      errorMessage = nil
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  func request<Value: Sendable>(
    _ operation: (PixivAccess?) async throws -> Value
  ) async throws -> Value {
    guard savedSession != nil else { return try await operation(nil) }
    let currentRevision = revision
    let token = try await token()
    try Task.checkCancellation()
    guard revision == currentRevision else { throw CancellationError() }
    do {
      return try await operation(access(token))
    } catch PixivError.authenticationRequired {
      // Another request may already have replaced the rejected token.
      guard revision == currentRevision else { throw CancellationError() }
      if accessToken == token { expiration = .distantPast }
      let renewed = try await self.token()
      try Task.checkCancellation()
      guard revision == currentRevision else { throw CancellationError() }
      return try await operation(access(renewed))
    }
  }

  func setBookmark(_ enabled: Bool, artworkID: Int64) async throws {
    try await request { access in
      guard let access else { throw PixivError.authenticationRequired }
      try await client.setBookmark(enabled, artworkID: artworkID, access: access)
    }
    bookmarkRevision += 1
  }

  func setNovelBookmark(_ enabled: Bool, novelID: Int64) async throws {
    try await request { access in
      guard let access else { throw PixivError.authenticationRequired }
      try await client.setNovelBookmark(enabled, novelID: novelID, access: access)
    }
    bookmarkRevision += 1
  }

  func setWatching(_ enabled: Bool, series: WorkSeries, kind: SeriesKind) async throws {
    try await request { access in
      guard let access else { throw PixivError.authenticationRequired }
      try await client.setWatching(enabled, series: series, kind: kind, access: access)
    }
    seriesRevision += 1
  }

  func setArtistFollowed(_ enabled: Bool, id: Int64, privately: Bool) async throws {
    try await request { access in
      guard let access else { throw PixivError.authenticationRequired }
      try await client.setArtistFollowed(enabled, id: id, isPrivate: privately, access: access)
    }
    followRevision += 1
  }

  private func token() async throws -> String {
    if let accessToken, expiration.timeIntervalSinceNow > 30 { return accessToken }
    if let refreshTask { return try await refreshTask.value }
    guard let configuration, let savedSession else { throw PixivError.authenticationRequired }
    let currentRevision = revision
    let task = Task {
      defer {
        if revision == currentRevision { refreshTask = nil }
      }

      do {
        let tokens = try await exchange(.refresh(savedSession.refreshToken), using: configuration)
        try Task.checkCancellation()
        guard revision == currentRevision else { throw CancellationError() }
        if let profile = tokens.user, profile.id != savedSession.user.id {
          throw PixivError.unexpectedResponse
        }
        try save(tokens, user: tokens.user ?? savedSession.user)
        return tokens.accessToken
      } catch PixivError.sessionExpired {
        guard revision == currentRevision else { throw CancellationError() }
        signOut()
        if user == nil { errorMessage = PixivError.sessionExpired.localizedDescription }
        throw PixivError.authenticationRequired
      }
    }
    refreshTask = task
    return try await task.value
  }

  private func save(_ tokens: PixivTokens, user: PixivTokens.User) throws {
    let record = StoredSession(refreshToken: tokens.refreshToken, user: user)
    try record.write()
    savedSession = record
    self.user = user
    accessToken = tokens.accessToken
    expiration = Date().addingTimeInterval(tokens.expiresIn)
  }

  private func exchange(
    _ grant: PixivGrant, using configuration: PixivOAuthConfiguration
  ) async throws -> PixivTokens {
    let stamp = access("")
    return try await client.exchange(
      grant, configuration: configuration,
      clientTime: stamp.clientTime, clientHash: stamp.clientHash)
  }

  private func access(_ token: String) -> PixivAccess {
    let time = ISO8601DateFormatter().string(from: Date())
    // Pixiv's existing request format uses MD5 here. PKCE uses SHA-256.
    let hash = Insecure.MD5.hash(data: Data((time + hashSalt).utf8))
      .map { String(format: "%02x", $0) }.joined()
    return PixivAccess(token: token, clientTime: time, clientHash: hash)
  }

  private func authorize(at url: URL) async throws -> URL {
    guard
      let window = UIApplication.shared.connectedScenes
        .compactMap({ $0 as? UIWindowScene })
        .filter({ $0.activationState == .foregroundActive })
        .flatMap(\.windows)
        .first(where: \.isKeyWindow)
    else { throw SignInError.presentationFailed }
    presentationWindow = window
    defer {
      browser = nil
      presentationWindow = nil
    }
    return try await withCheckedThrowingContinuation { continuation in
      let attempt = UUID()
      loginCallback = (attempt, continuation)
      let session = ASWebAuthenticationSession(
        url: url, callbackURLScheme: PixivOAuthConfiguration.callbackScheme
      ) { [weak self] url, error in
        Task { @MainActor in
          let result =
            url.map(Result<URL, Error>.success)
            ?? .failure(error ?? PixivError.loginRejected)
          self?.completeLogin(attempt, with: result)
        }
      }
      session.presentationContextProvider = self
      browser = session
      if !session.start() {
        completeLogin(attempt, with: .failure(SignInError.presentationFailed))
      }
    }
  }

  private func completeLogin(_ attempt: UUID, with result: Result<URL, Error>) {
    guard let (currentAttempt, callback) = loginCallback, currentAttempt == attempt else { return }
    loginCallback = nil
    callback.resume(with: result)
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    presentationWindow ?? ASPresentationAnchor()
  }

  private static func makeVerifier() throws -> String {
    var bytes = [UInt8](repeating: 0, count: 32)
    let status = bytes.withUnsafeMutableBytes {
      SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
    }
    guard status == errSecSuccess else { throw SignInError.randomFailed }
    return base64URL(Data(bytes))
  }

  private static func base64URL(_ data: Data) -> String {
    data.base64EncodedString()
      .replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }
}

private enum SignInError: LocalizedError {
  case presentationFailed
  case randomFailed
  case keychain

  var errorDescription: String? {
    switch self {
    case .presentationFailed: "无法打开 Pixiv 登录窗口。"
    case .randomFailed: "无法启动安全登录会话。"
    case .keychain: "无法访问此设备的钥匙串。"
    }
  }
}

private struct StoredSession: Codable {
  let refreshToken: String
  let user: PixivTokens.User

  private static var query: [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Bundle.main.bundleIdentifier ?? "org.pixshaft.ios",
      kSecAttrAccount as String: "pixiv-session",
    ]
  }

  static func read() throws -> Self? {
    var query = Self.query
    query[kSecReturnData as String] = true
    query[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data else { throw SignInError.keychain }
    return try JSONDecoder().decode(Self.self, from: data)
  }

  func write() throws {
    let data = try JSONEncoder().encode(self)
    let update = [kSecValueData as String: data]
    let status = SecItemUpdate(Self.query as CFDictionary, update as CFDictionary)
    if status == errSecItemNotFound {
      var query = Self.query
      query[kSecValueData as String] = data
      query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      guard SecItemAdd(query as CFDictionary, nil) == errSecSuccess else {
        throw SignInError.keychain
      }
    } else if status != errSecSuccess {
      throw SignInError.keychain
    }
  }

  static func remove() throws {
    let status = SecItemDelete(query as CFDictionary)
    guard status == errSecSuccess || status == errSecItemNotFound else {
      throw SignInError.keychain
    }
  }
}
