import Foundation

public enum ShaftAccountImportError: Equatable, LocalizedError {
  case invalidAccount, tooLarge, accountMismatch

  public var errorDescription: String? {
    switch self {
    case .invalidAccount: "没有找到有效的 Pixiv 刷新令牌。请选择旧版 Shaft 账号备份或粘贴刷新令牌。"
    case .tooLarge: "账号备份超过 128 MB。"
    case .accountMismatch: "Pixiv 返回的账号与备份中的账号不一致。"
    }
  }
}

public struct ShaftAccountImport: Sendable {
  private static let tokenAlphabet = CharacterSet(
    charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~+/=")
  public struct Account: Identifiable, Sendable {
    public let id: UUID = UUID()
    public let user: PixivTokens.User?
    public let refreshToken: String

    public func verifiedUser(in response: PixivTokens) throws -> PixivTokens.User {
      guard let verified = response.user, verified.id > 0 else { throw PixivError.unexpectedResponse }
      if let user, user.id != verified.id { throw ShaftAccountImportError.accountMismatch }
      return verified
    }
  }

  public static func read(from file: URL) throws -> [Account] {
    do {
      return try read(ShaftBackup.fileContents(at: file, maximumBytes: GzipBackup.maximumSize))
    } catch ShaftBackupError.tooLarge {
      throw ShaftAccountImportError.tooLarge
    }
  }

  public static func read(_ source: Data, allowingToken: Bool = true) throws -> [Account] {
    guard source.count <= GzipBackup.maximumSize else { throw ShaftAccountImportError.tooLarge }
    let uncompressed = source.starts(with: [0x1f, 0x8b]) ? try GzipBackup.decode(source) : source
    let data = uncompressed.starts(with: [0xef, 0xbb, 0xbf]) ? Data(uncompressed.dropFirst(3)) : uncompressed
    guard let first = data.drop(while: { [9, 10, 13, 32].contains($0) }).first else {
      throw ShaftAccountImportError.invalidAccount
    }
    let decoder = JSONDecoder()
    if first == UInt8(ascii: "{") {
      guard let payload = try? decoder.decode(Payload.self, from: data) else {
        throw ShaftAccountImportError.invalidAccount
      }
      let candidates = (payload.userEntityList ?? []).sorted { ($0.loginTime ?? 0) > ($1.loginTime ?? 0) }
        .compactMap { row -> Account? in
          guard let json = row.userGson, let record = try? decoder.decode(Record.self, from: Data(json.utf8)),
            let account = record.account, let user = account.user, user.id == row.userID
          else { return nil }
          return account
        }
      var seen: Set<Int64> = []
      let accounts = candidates.filter { $0.user.map { seen.insert($0.id).inserted } == true }
      if !accounts.isEmpty { return accounts }
      if let account = payload.record?.account { return [account] }
    } else if allowingToken, data.count <= 4_096, let text = String(data: data, encoding: .utf8),
      let account = Record(refreshToken: text, user: nil).account {
      return [account]
    }
    throw ShaftAccountImportError.invalidAccount
  }

  private struct Payload: Decodable {
    struct Row: Decodable {
      let userID: Int64?
      let userGson: String?
      let loginTime: Int64?
    }

    let userEntityList: [Row]?
    let record: Record?

    private enum CodingKeys: String, CodingKey { case userEntityList, response }

    init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      userEntityList = try container.decodeIfPresent([Row].self, forKey: .userEntityList)
      record = (try container.decodeIfPresent(Record.self, forKey: .response)) ?? (try? Record(from: decoder))
    }
  }

  private struct Record: Decodable {
    let refreshToken: String?
    let user: PixivTokens.User?

    private enum CodingKeys: String, CodingKey {
      case refreshToken = "refresh_token"
      case user
    }

    var account: Account? {
      guard let token = refreshToken?.trimmingCharacters(in: .whitespacesAndNewlines),
        !token.isEmpty, token.utf8.count <= 4_096,
        token.rangeOfCharacter(from: ShaftAccountImport.tokenAlphabet.inverted) == nil,
        user.map({ $0.id > 0 }) ?? true
      else { return nil }
      return Account(user: user, refreshToken: token)
    }
  }
}
