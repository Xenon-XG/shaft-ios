import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public struct ShaftServiceCredential: Codable, Sendable {
  fileprivate struct Renewal: Codable, Sendable {
    let accountID: Int64
    let sessionID: String
    let deviceID: String
    let generation: Int64
    let accessExpiresAt: Int64
    let refreshToken: String
    let refreshExpiresAt: Int64
  }

  fileprivate let accessToken: String
  fileprivate let renewal: Renewal?
  fileprivate var attempt: UUID?

  public var canRenew: Bool { renewal != nil }
  var isSourceSession: Bool {
    accessToken.hasPrefix("ps_at_dbg_") && renewal?.refreshToken.hasPrefix("ps_rt_dbg_") == true
  }

  public init?(accessToken: String) {
    let value = accessToken.trimmingCharacters(in: .whitespacesAndNewlines)
    guard Self.validToken(value) else { return nil }
    self.accessToken = value
    renewal = nil
  }

  private init(accessToken: String, renewal: Renewal) {
    self.accessToken = accessToken
    self.renewal = renewal
  }

  public static func importSession(_ data: Data, accountID: Int64) throws -> Self {
    let envelope = try ShaftServiceSession.decode(Envelope.self, from: data)
    guard let credential = envelope.credential(accountID: accountID, deviceID: envelope.device_id),
      let renewal = credential.renewal,
      renewal.refreshExpiresAt > Self.millisecondsNow
    else { throw ShaftServiceSession.Failure.incompatibleResponse }
    return credential
  }

  fileprivate func valid(for accountID: Int64) -> Bool {
    guard Self.validToken(accessToken) else { return false }
    guard let renewal else { return true }
    return renewal.accountID == accountID && renewal.generation > 0 &&
      Self.validIdentifier(renewal.sessionID) && Self.validIdentifier(renewal.deviceID) &&
      accessToken.hasPrefix("ps_at_") && renewal.refreshToken.hasPrefix("ps_rt_") &&
      accessToken.hasPrefix("ps_at_dbg_") == renewal.refreshToken.hasPrefix("ps_rt_dbg_") &&
      Self.validToken(renewal.refreshToken) && renewal.accessExpiresAt > 0 &&
      (renewal.refreshExpiresAt > renewal.accessExpiresAt ||
       (isSourceSession && renewal.refreshExpiresAt == renewal.accessExpiresAt))
  }

  fileprivate static var millisecondsNow: Int64 { Int64(Date.now.timeIntervalSince1970 * 1_000) }

  private static func validToken(_ value: String) -> Bool {
    let characters = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~+/=")
    return !value.isEmpty && value.utf8.count <= 4096 &&
      value.rangeOfCharacter(from: characters.inverted) == nil
  }

  private static func validIdentifier(_ value: String) -> Bool {
    !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
      value.utf8.count <= 256 && value.rangeOfCharacter(from: .controlCharacters) == nil
  }

  fileprivate struct Envelope: Decodable {
    let token_type: String
    let access_token: String
    let access_expires_at: Int64
    let refresh_token: String
    let refresh_expires_at: Int64
    let session_id: String
    let uid: Int64
    let generation: Int64
    let device_id: String?

    func credential(accountID: Int64, deviceID: String?) -> ShaftServiceCredential? {
      guard token_type == "Bearer", uid == accountID, accountID > 0, let deviceID,
        device_id == nil || device_id == deviceID else { return nil }
      let credential = ShaftServiceCredential(
        accessToken: access_token,
        renewal: Renewal(
          accountID: uid, sessionID: session_id, deviceID: deviceID, generation: generation,
          accessExpiresAt: access_expires_at, refreshToken: refresh_token,
          refreshExpiresAt: refresh_expires_at))
      return credential.valid(for: accountID) ? credential : nil
    }
  }
}

public actor ShaftServiceSession {
  public enum Failure: LocalizedError, Equatable {
    case invalidRequest
    case incompatibleResponse
    case unauthorized
    case http(Int)

    public var errorDescription: String? {
      switch self {
      case .invalidRequest: "Shaft 服务请求无效。"
      case .incompatibleResponse: "Shaft 服务返回的记录与当前账号或协议不符。"
      case .unauthorized: "Shaft 服务会话无效或已过期，请更新连接。"
      case .http(let code): "Shaft 服务请求失败（HTTP \(code)）。"
      }
    }
  }

  public nonisolated let endpoint: URL
  public nonisolated let accountID: Int64
  public nonisolated let canRenew: Bool
  private let transport: PixivClient
  private let persist: (@Sendable (ShaftServiceCredential?) throws -> Void)?
  private var credential: ShaftServiceCredential?
  private var refreshTask: Task<String, Error>?

  public init?(
    endpoint: String, accountID: Int64, credential: ShaftServiceCredential,
    transport: PixivClient = PixivClient(),
    persist: (@Sendable (ShaftServiceCredential?) throws -> Void)? = nil
  ) {
    guard accountID > 0, credential.valid(for: accountID),
          let url = Self.httpsEndpoint(endpoint) else { return nil }
    self.endpoint = url
    self.accountID = accountID
    self.credential = credential
    self.transport = transport
    self.persist = persist
    canRenew = credential.canRenew && persist != nil
  }

  static func httpsEndpoint(_ endpoint: String) -> URL? {
    guard var parts = URLComponents(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
      parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
      parts.user == nil, parts.password == nil, parts.fragment == nil, parts.query == nil,
      (1...65_535).contains(parts.port ?? 443)
    else { return nil }
    parts.scheme = "https"
    parts.host = host.lowercased()
    if parts.port == 443 { parts.port = nil }
    while parts.percentEncodedPath.hasSuffix("/") { parts.percentEncodedPath.removeLast() }
    return parts.url
  }

  public func close() {
    credential = nil
    refreshTask?.cancel()
  }

  func request(
    _ method: String, path: String, parameters: [(String, String)] = [], body: Data? = nil
  ) async throws -> Data {
    let (data, response) = try await response(method, path: path, parameters: parameters, body: body)
    try Self.checkStatus(response)
    return data
  }

  func checkOpen() throws {
    try Task.checkCancellation()
    guard credential != nil else { throw Failure.unauthorized }
  }

  /// A source-authorized chat token may only go to this session's exact secure origin.
  func chatSocketRequest(retrying rejected: URLRequest? = nil) async throws -> URLRequest {
    try checkOpen()
    guard let credential, credential.isSourceSession, let renewal = credential.renewal,
      renewal.refreshExpiresAt > ShaftServiceCredential.millisecondsNow, endpoint.path.isEmpty,
      var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false) else { throw Failure.unauthorized }
    parts.scheme = "wss"
    parts.path = "/api/v1/chat/ws"
    parts.queryItems = [URLQueryItem(name: "uid", value: String(accountID)), URLQueryItem(name: "v", value: "43800")]
    guard let url = parts.url else { throw Failure.invalidRequest }
    var token = credential.accessToken
    if let rejected {
      guard rejected.url == url, let header = rejected.value(forHTTPHeaderField: "Authorization"),
        header.hasPrefix("Bearer ps_at_dbg_") else { throw Failure.invalidRequest }
      token = try await renew(replacing: String(header.dropFirst("Bearer ".count)))
    } else if canRenew, renewal.accessExpiresAt <= ShaftServiceCredential.millisecondsNow + 15_000 {
      token = try await renew(replacing: token)
    }
    try checkOpen()
    var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    return request
  }

  func response(
    _ method: String, path: String, parameters: [(String, String)] = [], body: Data? = nil
  ) async throws -> (Data, HTTPURLResponse) {
    try checkOpen()
    guard let credential else { throw Failure.unauthorized }
    let token: String
    if canRenew, let expiration = credential.renewal?.accessExpiresAt,
      expiration <= ShaftServiceCredential.millisecondsNow
    {
      token = try await renew(replacing: credential.accessToken)
    } else {
      token = credential.accessToken
    }
    var request = try makeRequest(method, path: path, parameters: parameters, body: body)
    request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
    request.setValue("2", forHTTPHeaderField: "X-Pixshaft-Auth-Version")
    let (data, response) = try await send(request)
    if response.statusCode == 401 {
      try rejectTerminal(response, token: token)
      if canRenew, response.value(forHTTPHeaderField: "X-Pixshaft-Auth-Refreshable") == "true" {
        let renewed = try await renew(replacing: token)
        request.setValue("Bearer " + renewed, forHTTPHeaderField: "Authorization")
        let (retriedData, retriedResponse) = try await send(request)
        if retriedResponse.statusCode == 401 { try rejectTerminal(retriedResponse, token: renewed) }
        return (retriedData, retriedResponse)
      }
    }
    return (data, response)
  }

  private func renew(replacing stale: String) async throws -> String {
    guard var credential, let renewal = credential.renewal, let persist,
      renewal.refreshExpiresAt > ShaftServiceCredential.millisecondsNow
    else { throw Failure.unauthorized }
    if credential.accessToken != stale { return credential.accessToken }
    if let refreshTask { return try await refreshTask.value }
    let attempt = credential.attempt ?? UUID()
    if credential.attempt == nil {
      credential.attempt = attempt
      try persist(credential)
      self.credential = credential
    }
    let task = Task {
      defer { refreshTask = nil }
      return try await rotate(renewal, attempt: attempt, persist: persist)
    }
    refreshTask = task
    return try await task.value
  }

  private func rotate(
    _ current: ShaftServiceCredential.Renewal, attempt: UUID,
    persist: @Sendable (ShaftServiceCredential?) throws -> Void
  ) async throws -> String {
    let body = try JSONEncoder().encode(RefreshRequest(refresh_token: current.refreshToken, device_id: current.deviceID))
    var request = try makeRequest("POST", path: "/v1/auth/token", body: body)
    request.setValue(attempt.uuidString, forHTTPHeaderField: "Idempotency-Key")
    let (data, response) = try await send(request)
    if response.statusCode == 400,
      let rejected = try? JSONDecoder().decode(GrantRejection.self, from: data),
      rejected.isTerminal
    {
      credential = nil
      try persist(nil)
      throw Failure.unauthorized
    }
    try Self.checkStatus(response)
    let result = try Self.decode(ShaftServiceCredential.Envelope.self, from: data)
    guard let replacement = result.credential(accountID: accountID, deviceID: current.deviceID),
      let renewal = replacement.renewal, renewal.sessionID == current.sessionID,
      renewal.generation > current.generation, renewal.accessExpiresAt > ShaftServiceCredential.millisecondsNow,
      credential?.renewal?.generation == current.generation,
      credential?.isSourceSession == replacement.isSourceSession
    else { throw Failure.incompatibleResponse }
    try Task.checkCancellation()
    try persist(replacement)
    credential = replacement
    return replacement.accessToken
  }

  private func rejectTerminal(_ response: HTTPURLResponse, token: String) throws {
    let reason = response.value(forHTTPHeaderField: "X-Pixshaft-Auth-Error")
    if (reason == "session_revoked" || reason == "session_expired"), credential?.accessToken == token {
      close()
      try persist?(nil)
      throw Failure.unauthorized
    }
  }

  private func makeRequest(
    _ method: String, path: String, parameters: [(String, String)] = [], body: Data? = nil
  ) throws -> URLRequest {
    guard var parts = URLComponents(url: endpoint, resolvingAgainstBaseURL: false)
    else { throw Failure.invalidRequest }
    parts.percentEncodedPath += path
    if !parameters.isEmpty {
      parts.queryItems = parameters.map { URLQueryItem(name: $0.0, value: $0.1) }
      parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
    }
    guard let url = parts.url else { throw Failure.invalidRequest }
    var request = URLRequest(url: url)
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    if let body {
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }
    return request
  }

  private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    try Task.checkCancellation()
    guard credential != nil else { throw Failure.unauthorized }
    let (data, response) = try await transport.httpResponse(for: request)
    try Task.checkCancellation()
    guard credential != nil else { throw Failure.unauthorized }
    guard response.url == request.url else { throw Failure.incompatibleResponse }
    return (data, response)
  }

  static func decode<Value: Decodable>(_ type: Value.Type, from data: Data) throws -> Value {
    do { return try JSONDecoder().decode(type, from: data) }
    catch { throw Failure.incompatibleResponse }
  }

  static func checkStatus(_ response: HTTPURLResponse) throws {
    if response.statusCode == 401 || response.statusCode == 403 { throw Failure.unauthorized }
    guard (200..<300).contains(response.statusCode) else { throw Failure.http(response.statusCode) }
  }

  private struct RefreshRequest: Encodable {
    let grant_type = "refresh_token"
    let refresh_token: String
    let device_id: String
  }

  private struct GrantRejection: Decodable {
    let error: String?
    let code: String?

    var isTerminal: Bool {
      [error, code].compactMap { $0 }.contains { $0 == "invalid_grant" || $0 == "token_reuse_detected" }
    }
  }
}
