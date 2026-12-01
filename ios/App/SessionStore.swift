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
  let snapshots = FeedSnapshots(
    directory: URL.cachesDirectory.appending(path: "PixShaft/Feeds", directoryHint: .isDirectory))
  private(set) var pendingChanges: [PendingChange] = []
  private(set) var syncError: String?
  private(set) var user: PixivTokens.User?
  private(set) var accounts: [PixivTokens.User] = []
  private(set) var revision = UUID()
  private(set) var bookmarkRevision = 0
  private(set) var novelMarkerRevision = 0
  private(set) var seriesRevision = 0
  private(set) var followRevision = 0
  private(set) var signingIn = false
  private(set) var errorMessage: String?

  @ObservationIgnored private let changes = PendingChanges(
    directory: URL.applicationSupportDirectory.appending(
      path: "PixShaft/AccountChanges", directoryHint: .isDirectory))
  @ObservationIgnored private var syncTask: Task<Void, Never>?
  @ObservationIgnored private var rescanChanges = false

  @ObservationIgnored private let configuration: PixivOAuthConfiguration?
  @ObservationIgnored private let hashSalt: String
  @ObservationIgnored private var vault = SessionVault()
  @ObservationIgnored private var vaultLoaded = false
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
        try loadVault()
      } catch {
        errorMessage = error.localizedDescription
      }
    }
  }

  func signIn() async {
    guard let configuration, !signingIn else { return }
    signingIn = true
    errorMessage = nil
    defer { signingIn = false }
    do {
      if !vaultLoaded { try loadVault() }
      let verifier = try Self.makeVerifier()
      let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
      let redirect = try await authorize(
        at: configuration.loginURL(challenge: challenge), ephemeral: !accounts.isEmpty)
      guard let code = PixivOAuthConfiguration.authorizationCode(from: redirect) else {
        throw PixivError.loginRejected
      }
      let tokens = try await exchange(.code(code, verifier: verifier), using: configuration)
      guard let profile = tokens.user, profile.id > 0 else { throw PixivError.unexpectedResponse }
      try save(tokens, user: profile, activate: true)
    } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
      return
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  func signOut() {
    if let id = user?.id { removeAccount(id) }
  }

  func switchAccount(to id: Int64?) {
    guard !signingIn, vault.activeID != id else { return }
    guard id == nil || vault.sessions.contains(where: { $0.user.id == id }) else { return }
    var updated = vault
    updated.activeID = id
    do {
      try commit(updated)
      resetAccess()
      errorMessage = nil
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  func removeAccount(_ id: Int64, keepingChanges: Bool = false) {
    guard vault.sessions.contains(where: { $0.user.id == id }) else { return }
    var updated = vault
    updated.sessions.removeAll { $0.user.id == id }
    let wasActive = updated.activeID == id
    if wasActive { updated.activeID = nil }
    do {
      try commit(updated)
      if wasActive { resetAccess() }
      Task {
        if !keepingChanges {
          do { try await changes.removeAll(accountID: id) } catch {
            errorMessage = error.localizedDescription
          }
        }
        await snapshots.remove(accountID: id)
      }
      errorMessage = nil
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  private func commit(_ changes: SessionVault) throws {
    try changes.write()
    apply(changes)
  }

  private func loadVault() throws {
    apply(try SessionVault.read())
  }

  private func apply(_ changes: SessionVault) {
    vault = changes
    vaultLoaded = true
    accounts = changes.sessions.map(\.user)
    user = changes.activeSession?.user
  }

  private func resetAccess() {
    refreshTask?.cancel()
    refreshTask = nil
    accessToken = nil
    expiration = .distantPast
    revision = UUID()
    syncTask?.cancel()
    syncTask = nil
    rescanChanges = false
    pendingChanges = []
    syncError = nil
    startChangeSync()
  }

  func request<Value: Sendable>(
    _ operation: (PixivAccess?) async throws -> Value
  ) async throws -> Value {
    let currentRevision = revision
    guard vault.activeSession != nil else {
      let result = try await operation(nil)
      try Task.checkCancellation()
      guard revision == currentRevision else { throw CancellationError() }
      return result
    }
    let token = try await token()
    try Task.checkCancellation()
    guard revision == currentRevision else { throw CancellationError() }
    do {
      let result = try await operation(access(token))
      try Task.checkCancellation()
      guard revision == currentRevision else { throw CancellationError() }
      return result
    } catch PixivError.authenticationRequired {
      // Another request may already have replaced the rejected token.
      guard revision == currentRevision else { throw CancellationError() }
      if accessToken == token { expiration = .distantPast }
      let renewed = try await self.token()
      try Task.checkCancellation()
      guard revision == currentRevision else { throw CancellationError() }
      let result = try await operation(access(renewed))
      try Task.checkCancellation()
      guard revision == currentRevision else { throw CancellationError() }
      return result
    }
  }

  func setBookmark(
    _ enabled: Bool, artworkID: Int64, visibility: WorkVisibility = .privateOnly,
    tags: [String] = []
  ) async throws {
    try await enqueue(
      PendingChange(
        kind: .artworkBookmark, targetID: artworkID, enabled: enabled,
        bookmarkVisibility: visibility, bookmarkTags: tags))
  }

  func setNovelBookmark(
    _ enabled: Bool, novelID: Int64, visibility: WorkVisibility = .privateOnly,
    tags: [String] = []
  ) async throws {
    try await enqueue(
      PendingChange(
        kind: .novelBookmark, targetID: novelID, enabled: enabled,
        bookmarkVisibility: visibility, bookmarkTags: tags))
  }

  func setNovelMarker(page: Int?, novelID: Int64) async throws {
    try await request { access in
      guard let access else { throw PixivError.authenticationRequired }
      try await client.setNovelMarker(page: page, novelID: novelID, access: access)
    }
    novelMarkerRevision &+= 1
  }

  func setWatching(_ enabled: Bool, series: WorkSeries, kind: SeriesKind) async throws {
    try await request { access in
      guard let access else { throw PixivError.authenticationRequired }
      try await client.setWatching(enabled, series: series, kind: kind, access: access)
    }
    seriesRevision += 1
  }

  func setArtistFollowed(_ enabled: Bool, id: Int64, privately: Bool) async throws {
    try await enqueue(
      PendingChange(kind: .artistFollow, targetID: id, enabled: enabled, privately: privately))
  }

  func pendingChange(_ kind: PendingChange.Kind, targetID: Int64) -> PendingChange? {
    pendingChanges.first { $0.kind == kind && $0.targetID == targetID }
  }

  func startChangeSync() {
    guard let accountID = user?.id else { return }
    guard syncTask == nil else {
      rescanChanges = true
      return
    }
    let scope = revision
    syncTask = Task {
      defer {
        if revision == scope {
          syncTask = nil
          if rescanChanges {
            rescanChanges = false
            startChangeSync()
          }
        }
      }
      await syncChanges(accountID: accountID, scope: scope)
    }
  }

  func retryChange(_ change: PendingChange) async {
    guard let accountID = user?.id else { return }
    do {
      try await changes.setFailure(nil, id: change.id, accountID: accountID)
      if user?.id == accountID { startChangeSync() }
    } catch {
      if user?.id == accountID { syncError = error.localizedDescription }
    }
  }

  private func enqueue(_ change: PendingChange) async throws {
    guard let accountID = user?.id else { throw PixivError.authenticationRequired }
    let scope = revision
    try await changes.enqueue(change, accountID: accountID)
    if revision == scope {
      pendingChanges.removeAll { $0.kind == change.kind && $0.targetID == change.targetID }
      pendingChanges.append(change)
      startChangeSync()
    }
  }

  private func syncChanges(accountID: Int64, scope: UUID) async {
    var networkFailures = 0
    do {
      while !Task.isCancelled && revision == scope {
        let pending = try await changes.list(accountID: accountID)
        guard revision == scope, !Task.isCancelled else { return }
        pendingChanges = pending
        syncError = nil
        guard let next = pending.first(where: { $0.failure == nil }) else { return }
        do {
          try await request { access in
            guard let access else { throw PixivError.authenticationRequired }
            try await transmit(next, access: access)
          }
        } catch {
          guard revision == scope, !Task.isCancelled else { return }
          if Self.canRetry(error) {
            networkFailures = min(networkFailures + 1, 5)
            syncError = error.localizedDescription
            try await Task.sleep(for: .seconds(1 << networkFailures))
          } else {
            try await changes.setFailure(
              error.localizedDescription, id: next.id, accountID: accountID)
          }
          continue
        }
        try await changes.remove(next.id, accountID: accountID)
        guard revision == scope, !Task.isCancelled else { return }
        networkFailures = 0
        switch next.kind {
        case .artworkBookmark, .novelBookmark: bookmarkRevision &+= 1
        case .artistFollow: followRevision &+= 1
        }
      }
    } catch {
      if revision == scope, !Task.isCancelled { syncError = error.localizedDescription }
    }
  }

  private func transmit(_ change: PendingChange, access: PixivAccess) async throws {
    switch change.kind {
    case .artworkBookmark:
      try await client.setBookmark(
        change.enabled, artworkID: change.targetID,
        visibility: change.bookmarkVisibility ?? .privateOnly,
        tags: change.bookmarkTags ?? [], access: access)
    case .novelBookmark:
      try await client.setNovelBookmark(
        change.enabled, novelID: change.targetID,
        visibility: change.bookmarkVisibility ?? .privateOnly,
        tags: change.bookmarkTags ?? [], access: access)
    case .artistFollow:
      try await client.setArtistFollowed(
        change.enabled, id: change.targetID, isPrivate: change.privately, access: access)
    }
  }

  private static func canRetry(_ error: any Error) -> Bool {
    if let network = error as? URLError {
      switch network.code {
      case .notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotConnectToHost,
        .cannotFindHost, .dnsLookupFailed, .resourceUnavailable, .dataNotAllowed,
        .internationalRoamingOff:
        return true
      default:
        return false
      }
    }
    if case .http(let status) = error as? PixivError {
      return status == 408 || status == 429 || (500...599).contains(status)
    }
    return false
  }

  private func token() async throws -> String {
    if let accessToken, expiration.timeIntervalSinceNow > 30 { return accessToken }
    if let refreshTask { return try await refreshTask.value }
    guard let configuration, let savedSession = vault.activeSession else {
      throw PixivError.authenticationRequired
    }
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
        removeAccount(savedSession.user.id, keepingChanges: true)
        if user == nil { errorMessage = PixivError.sessionExpired.localizedDescription }
        throw PixivError.authenticationRequired
      }
    }
    refreshTask = task
    return try await task.value
  }

  private func save(
    _ tokens: PixivTokens, user: PixivTokens.User, activate: Bool = false
  ) throws {
    var updated = vault
    let record = StoredSession(refreshToken: tokens.refreshToken, user: user)
    if let index = updated.sessions.firstIndex(where: { $0.user.id == user.id }) {
      updated.sessions[index] = record
    } else {
      updated.sessions.append(record)
    }
    if activate { updated.activeID = user.id }
    try commit(updated)
    if activate { resetAccess() }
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

  private func authorize(at url: URL, ephemeral: Bool) async throws -> URL {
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
      session.prefersEphemeralWebBrowserSession = ephemeral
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
}

private struct SessionVault: Codable {
  private static let currentKey = "pixiv-sessions-v2"
  private static let legacyKey = "pixiv-session"

  var sessions: [StoredSession] = []
  var activeID: Int64?

  var activeSession: StoredSession? {
    sessions.first { $0.user.id == activeID }
  }

  static func read() throws -> Self {
    let decoder = JSONDecoder()
    if let saved = try data(for: currentKey) {
      return try decoder.decode(Self.self, from: saved)
    }
    if let legacy = try data(for: legacyKey) {
      let record = try decoder.decode(StoredSession.self, from: legacy)
      let imported = Self(sessions: [record], activeID: record.user.id)
      try imported.write()
      SecItemDelete(query(legacyKey) as CFDictionary)
      return imported
    }
    return Self()
  }

  func write() throws {
    let data = try JSONEncoder().encode(self)
    let attributes = Self.query(Self.currentKey)
    let update = [kSecValueData as String: data]
    let status = SecItemUpdate(attributes as CFDictionary, update as CFDictionary)
    if status == errSecItemNotFound {
      var entry = attributes
      entry[kSecValueData as String] = data
      entry[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
      guard SecItemAdd(entry as CFDictionary, nil) == errSecSuccess else {
        throw SignInError.keychain
      }
    } else if status != errSecSuccess {
      throw SignInError.keychain
    }
  }

  private static func data(for key: String) throws -> Data? {
    var lookup = query(key)
    lookup[kSecReturnData as String] = true
    lookup[kSecMatchLimit as String] = kSecMatchLimitOne
    var result: CFTypeRef?
    let status = SecItemCopyMatching(lookup as CFDictionary, &result)
    if status == errSecItemNotFound { return nil }
    guard status == errSecSuccess, let data = result as? Data else { throw SignInError.keychain }
    return data
  }

  private static func query(_ key: String) -> [String: Any] {
    [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: Bundle.main.bundleIdentifier ?? "org.pixshaft.ios",
      kSecAttrAccount as String: key,
    ]
  }
}
