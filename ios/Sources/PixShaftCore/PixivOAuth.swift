import Foundation

public struct PixivOAuthConfiguration: Sendable {
  static let redirectURI = "https://app-api.pixiv.net/web/v1/users/auth/pixiv/callback"
  public static let callbackScheme = "pixiv"

  let clientID: String
  let clientSecret: String

  public init?(clientID: String, clientSecret: String) {
    guard !clientID.isEmpty, !clientSecret.isEmpty else { return nil }
    self.clientID = clientID
    self.clientSecret = clientSecret
  }

  public func loginURL(challenge: String, creatingAccount: Bool = false) -> URL {
    PixivClient.url(
      "app-api.pixiv.net", path: creatingAccount ? "/web/v1/provisional-accounts/create" : "/web/v1/login",
      parameters: [
        ("code_challenge", challenge), ("code_challenge_method", "S256"),
        ("client", "pixiv-android"),
      ])
  }

  public static func authorizationCode(from url: URL) -> String? {
    guard url.scheme == callbackScheme, url.host == "account", url.path == "/login",
      let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
      components.user == nil, components.password == nil, components.port == nil,
      components.fragment == nil,
      let items = components.queryItems,
      !items.contains(where: { $0.name == "error" })
    else { return nil }
    let codes = items.filter { $0.name == "code" }
    guard codes.count == 1, let code = codes[0].value, !code.isEmpty else { return nil }
    return code
  }
}

public struct PixivLoginProfile: Codable, Sendable {
  public let configuration: PixivOAuthConfiguration
  public let hashSalt: String
  public var clientID: String { configuration.clientID }
  public var clientSecret: String { configuration.clientSecret }

  public init?(clientID: String, clientSecret: String, hashSalt: String) {
    let values = [clientID, clientSecret, hashSalt].map {
      $0.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    guard values.allSatisfy({
      !$0.isEmpty && $0.rangeOfCharacter(from: .controlCharacters) == nil
    }), let configuration = PixivOAuthConfiguration(clientID: values[0], clientSecret: values[1])
    else { return nil }
    self.configuration = configuration
    self.hashSalt = values[2]
  }

  private enum CodingKeys: String, CodingKey { case clientID, clientSecret, hashSalt }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    guard let profile = Self(
      clientID: try values.decode(String.self, forKey: .clientID),
      clientSecret: try values.decode(String.self, forKey: .clientSecret),
      hashSalt: try values.decode(String.self, forKey: .hashSalt)
    ) else {
      throw DecodingError.dataCorrupted(
        .init(codingPath: decoder.codingPath, debugDescription: "Invalid Pixiv login profile"))
    }
    self = profile
  }

  public func encode(to encoder: any Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(configuration.clientID, forKey: .clientID)
    try values.encode(configuration.clientSecret, forKey: .clientSecret)
    try values.encode(hashSalt, forKey: .hashSalt)
  }
}

public enum PixivGrant: Sendable {
  case code(String, verifier: String)
  case refresh(String)

  func rejection(status: Int, body: Data) -> PixivError {
    guard status == 400 || status == 401 || status == 403 else { return .http(status) }
    let sample = Data(body.prefix(16_384))
    let diagnostic: String
    if let fields = try? JSONSerialization.jsonObject(with: sample) {
      diagnostic = Self.failureMessages(in: fields, depth: 0).joined(separator: " ").lowercased()
    } else {
      diagnostic = String(decoding: sample, as: UTF8.self).lowercased()
    }
    if ["invalid_client", "invalid client", "unauthorized_client", "invalid x-client-hash"].contains(where: diagnostic.contains) {
      return .oauthClientRejected
    }
    if case .refresh = self {
      if ["token_revoked", "expired_token", "refresh token expired", "refresh token revoked"].contains(where: diagnostic.contains) {
        return .sessionExpired
      }
      if ["invalid_grant", "invalid refresh token", "token_reuse_detected"].contains(where: diagnostic.contains) {
        return .refreshRejected
      }
    }
    return status == 403 ? .forbidden : .loginRejected
  }

  private static func failureMessages(in value: Any, depth: Int) -> [String] {
    guard depth < 5 else { return [] }
    if let text = value as? String { return [text] }
    if let list = value as? [Any] {
      return list.flatMap { failureMessages(in: $0, depth: depth + 1) }
    }
    guard let object = value as? [String: Any] else { return [] }
    let keys = ["error", "errors", "message", "code", "system", "error_description", "response"]
    return keys.compactMap { object[$0] }.flatMap { failureMessages(in: $0, depth: depth + 1) }
  }
}

public struct PixivTokens: Decodable, Sendable {
  public struct User: Codable, Sendable {
    public let id: Int64
    public let name: String

    enum CodingKeys: String, CodingKey { case id, name }
    private enum LegacyKeys: String, CodingKey { case userID = "user_id" }

    public init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      let legacy = try decoder.container(keyedBy: LegacyKeys.self)
      let id = try values.decodeIfPresent(WireID.self, forKey: .id)?.value
      let userID = try legacy.decodeIfPresent(WireID.self, forKey: .userID)?.value
      guard let resolved = id.flatMap({ $0 > 0 ? $0 : nil }) ?? userID, resolved > 0,
        userID == nil || userID == 0 || userID == resolved
      else {
        throw DecodingError.dataCorruptedError(forKey: .id, in: values, debugDescription: "Invalid user ID")
      }
      self.id = resolved
      name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
    }
  }

  public let accessToken: String
  public let refreshToken: String
  public let expiresIn: TimeInterval
  public let user: User?

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: Fields.CodingKeys.self)
    let root = try Fields(from: decoder)
    let wrapped = try? values.decode(Fields.self, forKey: .response)
    let payload: Fields
    if let wrapped, wrapped.accessToken?.isEmpty == false, wrapped.refreshToken?.isEmpty == false {
      payload = wrapped
    } else {
      payload = root
    }
    guard let access = payload.accessToken, !access.isEmpty,
      let refresh = payload.refreshToken, !refresh.isEmpty,
      wrapped?.accessToken == nil || root.accessToken == nil || wrapped?.accessToken == root.accessToken,
      wrapped?.refreshToken == nil || root.refreshToken == nil || wrapped?.refreshToken == root.refreshToken,
      wrapped?.user == nil || root.user == nil || wrapped?.user?.id == root.user?.id
    else {
      throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid OAuth response"))
    }
    accessToken = access
    refreshToken = refresh
    expiresIn = payload.expiresIn ?? root.expiresIn ?? 3600
    user = payload.user ?? root.user ?? wrapped?.user
  }

  private struct Fields: Decodable {
    enum CodingKeys: String, CodingKey {
      case accessToken = "access_token"
      case refreshToken = "refresh_token"
      case expiresIn = "expires_in"
      case user, response
    }

    let accessToken: String?
    let refreshToken: String?
    let expiresIn: TimeInterval?
    let user: User?

    init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      accessToken = try values.decodeIfPresent(String.self, forKey: .accessToken)
      refreshToken = try values.decodeIfPresent(String.self, forKey: .refreshToken)
      expiresIn = try values.decodeIfPresent(TimeInterval.self, forKey: .expiresIn)
      user = try? values.decode(User.self, forKey: .user)
    }
  }
}
