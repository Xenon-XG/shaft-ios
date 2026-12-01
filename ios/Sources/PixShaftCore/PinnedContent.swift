import Foundation

public struct PinnedContent {
  public enum Category: String, CaseIterable {
    case tags, artists, history

    public var title: String {
      switch self {
      case .tags: "置顶标签"
      case .artists: "置顶画师"
      case .history: "搜索历史"
      }
    }
  }

  public enum Format: CaseIterable {
    case text, xml
  }

  public struct SearchEntry: Identifiable, Hashable {
    public let scope: SearchScope
    public let search: RememberedSearch
    public var id: Self { self }

    public static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.scope == rhs.scope && lhs.search.text == rhs.search.text
    }

    public func hash(into hasher: inout Hasher) {
      hasher.combine(scope)
      hasher.combine(search.text)
    }

    public var scopeTitle: String {
      switch scope {
      case .artwork: "作品"
      case .novel: "小说"
      case .artist: "画师"
      }
    }

    fileprivate var type: String {
      let text = search.text
      if search.exactTag == true { return "keyword" }
      if let url = URL(string: text), ["http", "https"].contains(url.scheme ?? ""), url.host != nil {
        return "url"
      }
      let isID = Int64(text).map { $0 > 0 } ?? false
      switch scope {
      case .artwork: return isID ? "illust_id" : "keyword"
      case .novel: return isID ? "novel_id" : "other"
      case .artist: return isID ? "user_id" : "user_keyword"
      }
    }
  }

  public let tags: [SearchEntry]
  public let artists: [PinnedArtist]
  public let history: [SearchEntry]

  public init(searches: [String: [RememberedSearch]], artists: [PinnedArtist]) {
    let entries = SearchScope.allCases.flatMap { scope in
      (searches[scope.rawValue] ?? []).map { SearchEntry(scope: scope, search: $0) }
    }.sorted { ($0.search.updatedAt ?? .distantPast) > ($1.search.updatedAt ?? .distantPast) }
    self.init(tags: entries.filter(\.search.pinned), artists: artists, history: entries.filter { !$0.search.pinned })
  }

  private init(tags: [SearchEntry], artists: [PinnedArtist], history: [SearchEntry]) {
    self.tags = tags
    self.artists = artists
    self.history = history
  }

  public func count(_ category: Category) -> Int {
    switch category {
    case .tags: tags.count
    case .artists: artists.count
    case .history: history.count
    }
  }

  public func filtered(by query: String) -> Self {
    let tokens = Self.normalize(query).split(whereSeparator: \.isWhitespace)
    guard !tokens.isEmpty else { return self }

    func matches(_ fields: String?...) -> Bool {
      let normalized = fields.compactMap { $0 }.map(Self.normalize)
      return tokens.allSatisfy { token in normalized.contains { $0.contains(token) } }
    }

    return Self(
      tags: tags.filter { matches($0.search.text, $0.search.tagTranslation, $0.scopeTitle) },
      artists: artists.filter { matches($0.name, $0.handle, String($0.id)) },
      history: history.filter { matches($0.search.text, $0.scopeTitle) })
  }

  public func formatted(as format: Format, categories: Set<Category>, exportedAt: Date = .now) -> String {
    switch format {
    case .text: plainText(categories)
    case .xml: xml(categories, exportedAt: exportedAt)
    }
  }

  private func plainText(_ categories: Set<Category>) -> String {
    Category.allCases.filter { categories.contains($0) && count($0) > 0 }.map { category in
      let lines: [String]
      switch category {
      case .tags:
        lines = tags.map { entry in
          let keyword = Self.oneLine(entry.search.text)
          guard let translation = entry.search.tagTranslation.map(Self.oneLine),
            !translation.isEmpty, translation != keyword else { return keyword }
          return "\(keyword)  (\(translation))"
        }
      case .artists:
        lines = artists.map { artist in
          let name = Self.oneLine(artist.name)
          let handle = Self.handle(artist.handle).map { "@\($0), " } ?? ""
          return "\(name)  (\(handle)UID: \(artist.id))"
        }
      case .history:
        lines = history.map { entry in
          let text = Self.oneLine(entry.search.text)
          return entry.type == "keyword" ? text : "\(text)  [\(entry.scopeTitle)]"
        }
      }
      let heading = categories.count > 1 ? "[\(category.title) (\(lines.count))]\n" : ""
      return heading + lines.joined(separator: "\n")
    }.joined(separator: "\n\n")
  }

  private func xml(_ categories: Set<Category>, exportedAt: Date) -> String {
    let date = ISO8601DateFormatter()
    func attribute(_ name: String, _ value: String?) -> String {
      guard let value, !value.isEmpty else { return "" }
      return " \(name)=\"\(Self.escapeXML(value))\""
    }

    var body = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n"
    body += "<pixiv_shaft_export\(attribute("exported_at", date.string(from: exportedAt)))>\n"
    if categories.contains(.tags) {
      body += "  <pinned_tags count=\"\(tags.count)\">\n"
      for entry in tags {
        body += "    <tag\(attribute("keyword", entry.search.text))\(attribute("scope", entry.scope.rawValue))"
        if entry.search.tagTranslation != entry.search.text {
          body += attribute("translated_name", entry.search.tagTranslation)
        }
        body += attribute("updated_at", entry.search.updatedAt.map(date.string(from:))) + " />\n"
      }
      body += "  </pinned_tags>\n"
    }
    if categories.contains(.artists) {
      body += "  <pinned_users count=\"\(artists.count)\">\n"
      for artist in artists {
        body += "    <user id=\"\(artist.id)\"\(attribute("name", artist.name))"
        body += attribute("account", Self.handle(artist.handle)) + " />\n"
      }
      body += "  </pinned_users>\n"
    }
    if categories.contains(.history) {
      body += "  <search_history count=\"\(history.count)\">\n"
      for entry in history {
        body += "    <entry\(attribute("keyword", entry.search.text))\(attribute("type", entry.type))"
        body += attribute("scope", entry.scope.rawValue)
        body += attribute("searched_at", entry.search.updatedAt.map(date.string(from:))) + " />\n"
      }
      body += "  </search_history>\n"
    }
    return body + "</pixiv_shaft_export>\n"
  }

  private static func normalize(_ text: String) -> String {
    let scalars = text.precomposedStringWithCompatibilityMapping.lowercased().unicodeScalars.map { scalar in
      switch scalar.value {
      case 0x30A1...0x30F6, 0x30FD...0x30FE: Unicode.Scalar(scalar.value - 0x60) ?? scalar
      default: scalar
      }
    }
    return String(String.UnicodeScalarView(scalars))
  }

  private static func handle(_ raw: String?) -> String? {
    guard let raw else { return nil }
    let handle = oneLine(raw).drop(while: { $0 == "@" })
    return handle.isEmpty ? nil : String(handle)
  }

  private static func oneLine(_ text: String) -> String {
    text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
  }

  private static func escapeXML(_ text: String) -> String {
    var escaped = ""
    for scalar in text.unicodeScalars {
      switch scalar.value {
      case 0x09: escaped += "&#9;"
      case 0x0A: escaped += "&#10;"
      case 0x0D: escaped += "&#13;"
      case 0x22: escaped += "&quot;"
      case 0x26: escaped += "&amp;"
      case 0x27: escaped += "&apos;"
      case 0x3C: escaped += "&lt;"
      case 0x3E: escaped += "&gt;"
      case 0x20...0xD7FF, 0xE000...0xFFFD, 0x10000...0x10FFFF: escaped.unicodeScalars.append(scalar)
      default: break
      }
    }
    return escaped
  }
}
