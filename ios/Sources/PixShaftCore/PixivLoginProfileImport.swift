import Foundation

public enum PixivLoginProfileImportError: LocalizedError {
  case tooLarge, invalidFormat, invalidFields

  public var errorDescription: String? {
    switch self {
    case .tooLarge: "配置文件超过 64 KB。"
    case .invalidFormat: "无法读取配置，请选择 UTF-8 编码的 XCConfig 或 JSON 文件。"
    case .invalidFields: "请确认文件中包含有效的客户端 ID、客户端密钥和哈希盐。"
    }
  }
}

extension PixivLoginProfile {
  public static let maximumImportBytes = 64 * 1024

  public static func importing(_ data: Data) throws -> Self {
    guard data.count <= maximumImportBytes else { throw PixivLoginProfileImportError.tooLarge }
    guard var text = String(data: data, encoding: .utf8) else {
      throw PixivLoginProfileImportError.invalidFormat
    }
    if text.first == "\u{feff}" { text.removeFirst() }
    text = text.trimmingCharacters(in: .whitespacesAndNewlines)

    let fields: [String: Any]
    if text.first == "{" || text.first == "[" {
      guard let object = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: Any]
      else { throw PixivLoginProfileImportError.invalidFormat }
      fields = object
    } else {
      fields = try xcconfigFields(in: text)
    }

    func value(_ keys: String...) throws -> String {
      let matches = keys.compactMap { fields[$0] }
      guard let first = matches.first as? String, matches.allSatisfy({ ($0 as? String) == first })
      else { throw PixivLoginProfileImportError.invalidFields }
      return first
    }
    guard let profile = try Self(
      clientID: value("PIXIV_CLIENT_ID", "clientID", "client_id"),
      clientSecret: value("PIXIV_CLIENT_SECRET", "clientSecret", "client_secret"),
      hashSalt: value("PIXIV_CLIENT_HASH_SALT", "hashSalt", "hash_salt", "client_hash_salt")
    ) else { throw PixivLoginProfileImportError.invalidFields }
    return profile
  }

  private static func xcconfigFields(in text: String) throws -> [String: String] {
    var fields: [String: String] = [:]
    for line in text.split(whereSeparator: \.isNewline) {
      guard let equals = line.firstIndex(of: "=") else { continue }
      let key = line[..<equals].trimmingCharacters(in: .whitespaces)
      guard ["PIXIV_CLIENT_ID", "PIXIV_CLIENT_SECRET", "PIXIV_CLIENT_HASH_SALT"].contains(key)
      else { continue }
      let raw = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
      let literal: String
      if raw.first == "\"" {
        let quoted = raw.dropFirst()
        guard let end = quoted.firstIndex(of: "\"") else { throw PixivLoginProfileImportError.invalidFormat }
        let tail = quoted[quoted.index(after: end)...].trimmingCharacters(in: .whitespaces)
        guard tail.isEmpty || tail.hasPrefix("//") else { throw PixivLoginProfileImportError.invalidFormat }
        literal = String(quoted[..<end])
      } else {
        let end = raw.range(of: "//")?.lowerBound ?? raw.endIndex
        literal = raw[..<end].trimmingCharacters(in: .whitespaces)
      }
      guard !literal.contains("$("), !literal.contains("${") else {
        throw PixivLoginProfileImportError.invalidFields
      }
      fields[key] = literal
    }
    return fields
  }
}
