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
  #if DEBUG && targetEnvironment(simulator)
  let client = GalleryMotionFixture.enabled ? GalleryMotionFixture.client() : PixivClient()
  #else
  let client = PixivClient()
  #endif
  let snapshots = FeedSnapshots(
    directory: URL.cachesDirectory.appending(path: "PixShaft/Feeds", directoryHint: .isDirectory))
  private(set) var pendingChanges: [PendingChange] = []
  private(set) var syncError: String?
  private(set) var user: PixivTokens.User?
  private(set) var accounts: [PixivTokens.User] = []
  private(set) var revision = UUID()
  private(set) var bookmarkRevision = 0
  // Match each request to its own successful write. A second successful heart
  // must never hide or replace the first one's recommendations.
  @ObservationIgnored private var feedConfirmations: [
    Int64: (id: UUID, action: @MainActor (PendingChange) -> Void)
  ] = [:]
  // Cards, including their @State, disappear in pure browsing and can return
  // in a different column. Keep successful writes on the account, not a cell.
  private var committedArtworkHearts: [Int64: (enabled: Bool, version: Int)] = [:]
  private(set) var novelMarkerRevision = 0
  private(set) var seriesRevision = 0
  private(set) var followRevision = 0
  private(set) var signingIn = false
  private(set) var pendingImports = PendingAccountImports()
  @ObservationIgnored private var pendingImportsLoaded = false
  private static let pendingImportsKey = "pixiv-pending-imports-v1"
  private(set) var errorMessage: String?
  private(set) var loginSource = LoginSource.guest

  enum LoginSource: String {
    case guest = "访客模式"
    case bundled = "构建内配置"
    case device = "本机配置"
  }

  @ObservationIgnored private let changes: PendingChanges
  @ObservationIgnored private var syncTask: Task<Void, Never>?
  @ObservationIgnored private var rescanChanges = false

  @ObservationIgnored private let bundledProfile: PixivLoginProfile?
  @ObservationIgnored private var loginProfile: PixivLoginProfile?
  @ObservationIgnored private var vault = PixivSessionVault()
  @ObservationIgnored private var vaultLoaded = false
  @ObservationIgnored private var accessToken: String?
  @ObservationIgnored private var expiration = Date.distantPast
  @ObservationIgnored private var refreshTask: Task<String, Error>?
  @ObservationIgnored private var browser: ASWebAuthenticationSession?
  @ObservationIgnored private var loginCallback: (UUID, CheckedContinuation<URL, Error>)?
  @ObservationIgnored private weak var presentationWindow: UIWindow?

  var canSignIn: Bool { loginSource != .guest }

  init(bundle: Bundle = .main) {
    func value(_ key: String) -> String {
      (bundle.object(forInfoDictionaryKey: key) as? String ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    bundledProfile = PixivLoginProfile(
      clientID: value("PixivClientID"), clientSecret: value("PixivClientSecret"),
      hashSalt: value("PixivClientHashSalt"))
    let queue = URL.applicationSupportDirectory.appending(
      path: "PixShaft/AccountChanges", directoryHint: .isDirectory)
    #if DEBUG && targetEnvironment(simulator)
    changes = PendingChanges(directory: GalleryMotionFixture.enabled
      ? URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
      : queue)
    #else
    changes = PendingChanges(directory: queue)
    #endif
    super.init()
    #if DEBUG && targetEnvironment(simulator)
    if GalleryMotionFixture.enabled {
      // No reads or writes to the simulator's saved profiles or accounts.
      // Signed-in fixture scenarios use a synthetic, in-memory identity.
      if (GalleryMotionFixture.bookmark || GalleryMotionFixture.rated || GalleryMotionFixture.lifecycleScenario == "account"),
        let fixture = try? JSONDecoder().decode(PixivTokens.User.self, from:
          Data(#"{"id":700000000047,"name":"测试访客"}"#.utf8))
      {
        loginProfile = PixivLoginProfile(
          clientID: "fixture-only", clientSecret: "fixture-only", hashSalt: "fixture-only")
        apply(PixivSessionVault(
          sessions: [.init(refreshToken: "fixture-only", user: fixture)], activeID: fixture.id))
        accessToken = "fixture-only"
        expiration = .distantFuture
      }
      return
    }
    #endif
    do {
      try loadPendingImports()
    } catch {
      errorMessage = "无法读取待恢复的账号。请在解锁设备后重试。"
    }
    do {
      if let data = try SessionKeychain.data(for: "pixiv-login-profile-v1") {
        loginProfile = try JSONDecoder().decode(PixivLoginProfile.self, from: data)
        loginSource = .device
      } else if let bundledProfile {
        loginProfile = bundledProfile
        loginSource = .bundled
      }
      if loginProfile != nil { try loadVault() }
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  func accountDocument(for id: Int64) throws -> Data {
    guard let account = vault.sessions.first(where: { $0.user.id == id }) else {
      throw PixivError.authenticationRequired
    }
    return try account.accountDocument()
  }

  private func loadPendingImports() throws {
    guard !pendingImportsLoaded else { return }
    if let data = try SessionKeychain.data(for: Self.pendingImportsKey) {
      pendingImports = try JSONDecoder().decode(PendingAccountImports.self, from: data)
    }
    pendingImportsLoaded = true
  }

  func queueImports(_ accounts: [ShaftAccountImport.Account]) throws {
    guard !accounts.isEmpty else { return }
    try loadPendingImports()
    var updated = pendingImports
    updated.add(accounts)
    try savePendingImports(updated)
  }

  func forgetImports(_ ids: Set<UUID>) throws {
    try loadPendingImports()
    var updated = pendingImports
    updated.remove(ids)
    guard updated.accounts.count != pendingImports.accounts.count else { return }
    try savePendingImports(updated)
  }

  private func savePendingImports(_ updated: PendingAccountImports) throws {
    let data = updated.accounts.isEmpty ? nil : try JSONEncoder().encode(updated)
    try SessionKeychain.write(data, for: Self.pendingImportsKey)
    pendingImports = updated
  }

  func setDeviceLoginProfile(_ profile: PixivLoginProfile?) throws {
    guard !signingIn else { throw SignInError.loginInProgress }
    let next = profile ?? bundledProfile
    let accounts = try readVault(for: next)
    let data = try profile.map { try JSONEncoder().encode($0) }
    try SessionKeychain.write(data, for: "pixiv-login-profile-v1")
    loginProfile = next
    loginSource = profile != nil ? .device : (next != nil ? .bundled : .guest)
    apply(accounts)
    resetAccess()
    errorMessage = nil
  }

  func signIn(creatingAccount: Bool = false) async {
    await beginSignIn { profile in
      let verifier = try Self.makeVerifier()
      let challenge = Self.base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
      let redirect = try await authorize(
        at: profile.configuration.loginURL(challenge: challenge, creatingAccount: creatingAccount),
        ephemeral: creatingAccount || !accounts.isEmpty)
      guard let code = PixivOAuthConfiguration.authorizationCode(from: redirect) else {
        throw PixivError.loginRejected
      }
      return (try await exchange(.code(code, verifier: verifier), using: profile), nil)
    }
  }

  func restoreAccount(_ account: ShaftAccountImport.Account, activate: Bool = false) async -> Bool {
    await beginSignIn(activate: activate || user == nil) { profile in
      let stamp = access("", salt: profile.hashSalt)
      let restored = try await client.restoreAccount(
        account, configuration: profile.configuration, clientTime: stamp.clientTime, clientHash: stamp.clientHash)
      return (restored.tokens, restored.user)
    }
  }

  @discardableResult
  private func beginSignIn(
    activate: Bool = true,
    exchangeTokens: (PixivLoginProfile) async throws -> (PixivTokens, PixivTokens.User?)
  ) async -> Bool {
    guard let profile = loginProfile, !signingIn else { return false }
    signingIn = true
    errorMessage = nil
    defer { signingIn = false }
    do {
      if !vaultLoaded { try loadVault() }
      let (tokens, verifiedUser) = try await exchangeTokens(profile)
      try Task.checkCancellation()
      guard let user = verifiedUser ?? tokens.user, user.id > 0 else { throw PixivError.unexpectedResponse }
      try save(tokens, user: user, activate: activate || vault.activeID == user.id)
      return true
    } catch is CancellationError {
      return false
    } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
      return false
    } catch {
      errorMessage = error.localizedDescription
      return false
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
    #if DEBUG && targetEnvironment(simulator)
    if GalleryMotionFixture.lifecycleScenario == "account" {
      apply(updated)
      resetAccess()
      accessToken = id == nil ? nil : "fixture-only"
      expiration = id == nil ? .distantPast : .distantFuture
      GalleryMotionFixture.note("switchAccount", id: id ?? 0)
      return
    }
    #endif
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

  private func commit(_ changes: PixivSessionVault) throws {
    guard let loginProfile else { throw PixivError.authenticationRequired }
    try SessionKeychain.write(JSONEncoder().encode(changes), for: Self.vaultKey(loginProfile.clientID))
    apply(changes)
  }

  private func loadVault() throws {
    apply(try readVault(for: loginProfile))
  }

  private func readVault(for profile: PixivLoginProfile?) throws -> PixivSessionVault {
    guard let profile else { return PixivSessionVault() }
    return try PixivSessionVault.restore(
      for: Self.vaultKey(profile.clientID), canMigrateLegacy: profile.clientID == bundledProfile?.clientID,
      read: SessionKeychain.data(for:), write: SessionKeychain.write(_:for:))
  }

  private static func vaultKey(_ clientID: String) -> String {
    "pixiv-sessions-v3-" + SHA256.hash(data: Data(clientID.utf8))
      .map { String(format: "%02x", $0) }.joined()
  }

  private func apply(_ changes: PixivSessionVault) {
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
    feedConfirmations.removeAll()
    committedArtworkHearts.removeAll()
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
    guard let loginProfile, vault.activeSession != nil else {
      let result = try await operation(nil)
      try Task.checkCancellation()
      guard revision == currentRevision else { throw CancellationError() }
      return result
    }
    let token = try await token()
    try Task.checkCancellation()
    guard revision == currentRevision else { throw CancellationError() }
    do {
      let result = try await operation(access(token, salt: loginProfile.hashSalt))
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
      let result = try await operation(access(renewed, salt: loginProfile.hashSalt))
      try Task.checkCancellation()
      guard revision == currentRevision else { throw CancellationError() }
      return result
    }
  }

  func setBookmark(
    _ enabled: Bool, artworkID: Int64, visibility: WorkVisibility = .privateOnly,
    tags: [String] = [], onConfirmed: (@MainActor (PendingChange) -> Void)? = nil
  ) async throws {
    let change = PendingChange(
      kind: .artworkBookmark, targetID: artworkID, enabled: enabled,
      bookmarkVisibility: visibility, bookmarkTags: tags)
    feedConfirmations.removeValue(forKey: artworkID)
    if enabled, let onConfirmed {
      // These callbacks are session-local. Restored offline changes do not
      // create unexpected insertions in a different browsing session.
      if feedConfirmations.count >= 32, let stale = feedConfirmations.keys.first {
        feedConfirmations.removeValue(forKey: stale)
      }
      feedConfirmations[artworkID] = (change.id, onConfirmed)
    }
    do { try await enqueue(change) }
    catch {
      if feedConfirmations[artworkID]?.id == change.id {
        feedConfirmations.removeValue(forKey: artworkID)
      }
      throw error
    }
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

  func committedHeart(for id: Int64) -> Bool? { committedArtworkHearts[id]?.enabled }

  func reconcileHearts(_ works: [Artwork], requestedAt version: Int, session: UUID) {
    // Ignore snapshots read from disk, superseded sessions and requests that
    // were already in flight when a newer write completed on this device.
    guard revision == session, !Task.isCancelled, !committedArtworkHearts.isEmpty else { return }
    for work in works {
      guard let cached = committedArtworkHearts[work.id],
            cached.version < version, cached.enabled != work.isBookmarked else { continue }
      committedArtworkHearts[work.id] = (work.isBookmarked, cached.version)
    }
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
    try await enqueueBatch([change], for: revision)
  }

  func enqueueBatch(_ batch: [PendingChange], for scope: UUID) async throws {
    guard let accountID = user?.id else { throw PixivError.authenticationRequired }
    guard revision == scope else { throw CancellationError() }
    let updated = try await changes.enqueue(batch, accountID: accountID)
    if revision == scope {
      pendingChanges = updated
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
            if feedConfirmations[next.targetID]?.id == next.id {
              feedConfirmations.removeValue(forKey: next.targetID)
            }
            try await changes.setFailure(
              error.localizedDescription, id: next.id, accountID: accountID)
          }
          continue
        }
        try await changes.remove(next.id, accountID: accountID)
        guard revision == scope, !Task.isCancelled else { return }
        networkFailures = 0
        if next.kind == .artworkBookmark {
          committedArtworkHearts[next.targetID] = (next.enabled, bookmarkRevision)
          #if DEBUG && targetEnvironment(simulator)
          if GalleryMotionFixture.bookmark {
            GalleryMotionFixture.note(next.enabled ? "committed" : "cleared", id: next.targetID)
          }
          #endif
          if committedArtworkHearts.count > 1024,
             let oldest = committedArtworkHearts.min(by: { $0.value.version < $1.value.version }) {
            committedArtworkHearts.removeValue(forKey: oldest.key)
          }
          if let completion = feedConfirmations[next.targetID], completion.id == next.id {
            feedConfirmations.removeValue(forKey: next.targetID)
            if next.enabled { completion.action(next) }
          }
        }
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
    case .artworkBookmark, .novelBookmark:
      try await client.applyBookmarkChange(change, access: access)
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
    guard let profile = loginProfile, let savedSession = vault.activeSession else {
      throw PixivError.authenticationRequired
    }
    let currentRevision = revision
    let task = Task {
      defer {
        if revision == currentRevision { refreshTask = nil }
      }

      do {
        let tokens = try await exchange(.refresh(savedSession.refreshToken), using: profile)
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
    let record = PixivSessionVault.Session(refreshToken: tokens.refreshToken, user: user)
    if let index = updated.sessions.firstIndex(where: { $0.user.id == user.id }) {
      updated.sessions[index] = record
    } else {
      updated.sessions.append(record)
    }
    if activate { updated.activeID = user.id }
    try commit(updated)
    if activate { resetAccess() }
    if vault.activeID == user.id {
      accessToken = tokens.accessToken
      expiration = Date().addingTimeInterval(tokens.expiresIn)
    }
  }

  private func exchange(
    _ grant: PixivGrant, using profile: PixivLoginProfile
  ) async throws -> PixivTokens {
    try Task.checkCancellation()
    let stamp = access("", salt: profile.hashSalt)
    return try await client.exchange(
      grant, configuration: profile.configuration,
      clientTime: stamp.clientTime, clientHash: stamp.clientHash)
  }

  private func access(_ token: String, salt: String) -> PixivAccess {
    let time = ISO8601DateFormatter().string(from: Date())
    // Pixiv's existing request format uses MD5 here. PKCE uses SHA-256.
    let hash = Insecure.MD5.hash(data: Data((time + salt).utf8))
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
  case loginInProgress

  var errorDescription: String? {
    switch self {
    case .presentationFailed: "无法打开 Pixiv 登录窗口。"
    case .randomFailed: "无法启动安全登录会话。"
    case .keychain: "无法访问此设备的钥匙串。"
    case .loginInProgress: "请先完成或取消当前登录。"
    }
  }
}

private enum SessionKeychain {
  static func write(_ data: Data?, for key: String) throws {
    let attributes = query(key)
    guard let data else {
      let status = SecItemDelete(attributes as CFDictionary)
      guard status == errSecSuccess || status == errSecItemNotFound else { throw SignInError.keychain }
      return
    }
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

  static func data(for key: String) throws -> Data? {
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
