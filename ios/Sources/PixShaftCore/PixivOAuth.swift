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
}

public struct PixivTokens: Decodable, Sendable {
  public struct User: Codable, Sendable {
    public let id: Int64
    public let name: String

    enum CodingKeys: String, CodingKey { case id, name }

    public init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      if let string = try? values.decode(String.self, forKey: .id), let id = Int64(string) {
        self.id = id
      } else {
        id = try values.decode(Int64.self, forKey: .id)
      }
      name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
    }
  }

  public let accessToken: String
  public let refreshToken: String
  public let expiresIn: TimeInterval
  public let user: User?

  enum CodingKeys: String, CodingKey {
    case accessToken = "access_token"
    case refreshToken = "refresh_token"
    case expiresIn = "expires_in"
    case user
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    accessToken = try values.decode(String.self, forKey: .accessToken)
    refreshToken = try values.decode(String.self, forKey: .refreshToken)
    expiresIn = try values.decodeIfPresent(TimeInterval.self, forKey: .expiresIn) ?? 3600
    user = try? values.decode(User.self, forKey: .user)
  }
}
