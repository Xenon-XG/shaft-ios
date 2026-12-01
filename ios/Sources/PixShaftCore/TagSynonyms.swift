import Foundation

public struct TagSynonymDictionary: Sendable {
  public struct Alias: Codable, Hashable, Identifiable, Sendable {
    public let name: String
    public let remark: String?
    public var id: String { name }

    public init(name: String, remark: String? = nil) {
      self.name = name
      self.remark = remark
    }
  }

  public struct Target: Encodable, Hashable, Identifiable, Sendable {
    public let name: String
    public let synonyms: [Alias]
    public var id: String { name }

    public init(name: String, synonyms: [Alias] = []) {
      self.name = name
      self.synonyms = synonyms
    }
  }

  public private(set) var targets: [Target]
  private var index: [String: [Int]]

  public init(targets: [Target] = []) {
    let normalized = Self.deduplicate(targets)
    self.targets = normalized
    self.index = [:]
    for (offset, target) in normalized.enumerated() {
      for tag in [target.name] + target.synonyms.map(\.name) {
        index[Self.key(tag), default: []].append(offset)
      }
    }
  }

  public static func read(_ data: Data) throws -> Self {
    let file = try JSONDecoder().decode(ImportFile.self, from: data)
    guard file.version == nil || file.version == 1 else { throw ShaftBackupError.unsupportedVersion }
    return Self(targets: file.targets.compactMap { row in
      guard let name = row.name else { return nil }
      let aliases = (row.synonyms ?? []).compactMap { alias in
        alias.name.map { Alias(name: $0, remark: alias.remark) }
      }
      return Target(name: name, synonyms: aliases)
    })
  }

  public static func bundled() throws -> Self {
    guard let url = Bundle.module.url(forResource: "Shaft-SynonymDict", withExtension: "json")
    else { throw CocoaError(.fileNoSuchFile) }
    return try read(Data(contentsOf: url, options: .mappedIfSafe))
  }

  public func encoded() throws -> Data {
    struct File: Encodable {
      let version = 1
      let targets: [Target]
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(File(targets: targets))
  }

  public func merging(_ other: Self) -> Self {
    Self(targets: targets + other.targets)
  }

  public func matching(_ tags: [String], translations: [String: [String]] = [:]) -> [Target] {
    var matches: Set<Int> = []
    for tag in tags {
      for name in [tag] + (translations[tag] ?? []) {
        matches.formUnion(index[Self.key(name)] ?? [])
      }
    }
    return matches.sorted().map { targets[$0] }
  }

  public static func validTarget(_ input: String) -> Bool {
    let name = input.trimmingCharacters(in: .whitespacesAndNewlines)
    return !name.isEmpty && name.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
  }

  private static func key(_ input: String) -> String {
    input.trimmingCharacters(in: .whitespacesAndNewlines)
      .precomposedStringWithCanonicalMapping.lowercased()
  }

  private static func deduplicate(_ entries: [Target]) -> [Target] {
    var names: [String] = []
    var targets: [String: Target] = [:]
    for entry in entries where validTarget(entry.name) {
      let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
      let targetKey = key(name)
      let current = targets[targetKey]
      if current == nil { names.append(targetKey) }
      var aliases = current?.synonyms ?? []
      var seen = Set(aliases.map { key($0.name) })
      for alias in entry.synonyms {
        let aliasKey = key(alias.name)
        guard !aliasKey.isEmpty, aliasKey != targetKey, seen.insert(aliasKey).inserted else {
          continue
        }
        let remark = alias.remark?.trimmingCharacters(in: .whitespacesAndNewlines)
        aliases.append(Alias(
          name: alias.name.trimmingCharacters(in: .whitespacesAndNewlines),
          remark: remark == "" ? nil : remark))
      }
      targets[targetKey] = Target(name: current?.name ?? name, synonyms: aliases)
    }
    return names.compactMap { targets[$0] }
  }

  private struct ImportFile: Decodable {
    struct Entry: Decodable {
      struct Alias: Decodable {
        let name: String?
        let remark: String?
      }

      let name: String?
      let synonyms: [Alias]?
    }

    let version: Int?
    let targets: [Entry]
  }
}

struct AppWorkTag: Decodable {
  let name: String?
  let translated_name: String?

  static func translations(_ tags: [Self]?) -> [String: [String]]? {
    let rows = (tags ?? []).compactMap { tag -> (String, [String])? in
      guard let name = tag.name, let translation = tag.translated_name, !translation.isEmpty
      else { return nil }
      return (name, [translation])
    }
    let values = Dictionary(rows, uniquingKeysWith: +)
    return values.isEmpty ? nil : values
  }
}

struct WebWorkTags: Decodable {
  struct Tag: Decodable {
    let tag: String
    let translation: [String: String]?

    init(from decoder: Decoder) throws {
      let fields = try decoder.container(keyedBy: CodingKeys.self)
      tag = try fields.decode(String.self, forKey: .tag)
      translation = try? fields.decode([String: String].self, forKey: .translation)
    }

    private enum CodingKeys: String, CodingKey { case tag, translation }
  }

  let tags: [Tag]
  var translations: [String: [String]]? {
    let rows = tags.compactMap { item -> (String, [String])? in
      guard let translation = item.translation, !translation.isEmpty else { return nil }
      return (item.tag, translation.values.sorted())
    }
    let values = Dictionary(rows, uniquingKeysWith: +)
    return values.isEmpty ? nil : values
  }
}
