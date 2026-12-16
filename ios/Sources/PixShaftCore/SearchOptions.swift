import Foundation

public struct SearchTerms: Equatable, Sendable {
  public let words: [String]

  public init(_ query: String) {
    words = query.split(whereSeparator: \.isWhitespace).map(String.init)
  }

  /// Pixiv treats space-separated tags as an intersection. OR keeps its operand order.
  public func matches(_ query: String) -> Bool {
    let other = SearchTerms(query).words
    if words.contains("OR") || other.contains("OR") { return words == other }
    return Set(words) == Set(other)
  }

  public func replacingWord(at index: Int, with input: String) -> String {
    guard words.indices.contains(index) else { return words.joined(separator: " ") }
    var updated = words
    let replacements = SearchTerms(input).words
    updated.replaceSubrange(index...index, with: replacements)
    if replacements.isEmpty, words[index] != "OR" {
      if updated.indices.contains(index), updated[index] == "OR" {
        updated.remove(at: index)
      } else if index > 0, updated[index - 1] == "OR" {
        updated.remove(at: index - 1)
      }
    }
    if !updated.contains("OR") {
      var seen = Set<String>()
      updated = updated.filter { seen.insert($0).inserted }
    }
    return updated.joined(separator: " ")
  }

  public var completionPrefix: String? {
    guard let last = words.last, last != "OR" else { return nil }
    let prefix = last.hasPrefix("-") ? String(last.dropFirst()) : last
    return prefix.isEmpty ? nil : prefix
  }

  public func completing(with tag: String) -> String {
    guard let last = words.last else { return tag }
    let term = last.hasPrefix("-") ? "-" + tag : tag
    return replacingWord(at: words.count - 1, with: term)
  }
}

public struct SearchOptions: Hashable, Codable, Sendable {
  /// Tag shortcuts, not a guarantee of the current number of bookmarks.
  /// Keep iOS's 300 alongside the complete legacy UsersYori set.
  public static let bookmarkTagPresets = [
    100, 300, 500, 1_000, 2_000, 5_000, 7_500, 10_000, 20_000, 30_000, 50_000, 100_000,
  ]

  public enum Rating: String, CaseIterable, Codable, Sendable {
    case safeOnly, includeR18, r18Only
  }

  public enum Sort: String, CaseIterable, Codable, Sendable {
    case newest = "date_desc"
    case oldest = "date_asc"
    case popularPreview = "popular_preview"
    case popular = "popular_desc"
    case popularMale = "popular_male_desc"
    case popularFemale = "popular_female_desc"

    fileprivate var webValue: String {
      switch self {
      case .newest: "date_d"
      case .oldest: "date"
      case .popularPreview, .popular: "popular_d"
      case .popularMale: "popular_male_d"
      case .popularFemale: "popular_female_d"
      }
    }
  }

  public enum Match: String, CaseIterable, Codable, Sendable {
    case partialTag = "partial_match_for_tags"
    case exactTag = "exact_match_for_tags"
    case titleAndCaption = "title_and_caption"
    case novelText = "text"
    case novelKeyword = "keyword"

    fileprivate var webValue: String {
      switch self {
      case .partialTag, .novelKeyword: "s_tag"
      case .exactTag: "s_tag_full"
      case .titleAndCaption, .novelText: "s_tc"
      }
    }
  }

  public enum Media: String, CaseIterable, Codable, Sendable {
    case illustrationsAndAnimations = "illust_and_ugoira"
    case illustrations = "illust"
    case manga
    case animations = "ugoira"
  }

  public enum Shape: String, CaseIterable, Codable, Sendable {
    case landscape, portrait, square
  }

  public enum Length: String, CaseIterable, Codable, Sendable {
    case characters = "text_length"
    case words = "word_count"
    case minutes = "reading_time"

    fileprivate var webRange: (min: String, max: String) {
      switch self {
      case .characters: ("tlt", "tgt")
      case .words: ("wlt", "wgt")
      case .minutes: ("rlt", "rgt")
      }
    }
  }

  public struct Bounds: Hashable, Codable, Sendable {
    public var minimum: Int?
    public var maximum: Int?

    public init(minimum: Int? = nil, maximum: Int? = nil) {
      self.minimum = minimum
      self.maximum = maximum
    }

    fileprivate func parameters(_ min: String, _ max: String) -> [(String, String)] {
      [
        minimum.map { (min, String($0)) },
        maximum.map { (max, String($0)) },
      ].compactMap { $0 }
    }
  }

  // Optional for decoding existing saved searches; nil is the all-ages default.
  public var rating: Rating?
  public var sort: Sort = .newest
  public var match: Match = .partialTag
  public var startDate: String?
  public var endDate: String?
  public var bookmarks = Bounds()
  public var bookmarkTagMinimum: Int?
  public var aiVisibility: ContentFilter.AIVisibility?
  public var language: String?
  public var hideBookmarked = false
  public var hidePotentialViolations = false

  public var media: Media?
  public var shape: Shape?
  public var width = Bounds()
  public var height = Bounds()
  public var drawingTool: String?

  public var novelGenre: Int?
  public var lengthUnit: Length = .characters
  public var length = Bounds()
  public var originalOnly = false
  public var replaceableOnly = false

  public init() {}

  /// Apply only options available to this scope and session. Do not mutate
  /// the stored preset when opening an account-only search as a guest.
  public func available(in scope: SearchScope, signedIn: Bool) -> Self {
    guard scope != .artist else { return Self() }
    var result = self
    if !signedIn {
      if sort != .oldest { result.sort = .newest }
      if match == .novelKeyword { result.match = .partialTag }
      result.hideBookmarked = false
      result.shape = nil
      result.width = Bounds()
      result.height = Bounds()
      result.drawingTool = nil
      result.language = nil
      result.novelGenre = nil
    }
    if scope == .novel {
      if result.sort == .popularMale || result.sort == .popularFemale { result.sort = .newest }
      if result.match == .titleAndCaption { result.match = .partialTag }
      result.media = nil
      result.shape = nil
      result.width = Bounds()
      result.height = Bounds()
      result.drawingTool = nil
    } else {
      if result.match == .novelKeyword || result.match == .novelText { result.match = .partialTag }
      result.novelGenre = nil
      result.lengthUnit = .characters
      result.length = Bounds()
      result.originalOnly = false
      result.replaceableOnly = false
    }
    return result
  }

  func taggedWord(_ word: String) -> String {
    guard let bookmarkTagMinimum, bookmarkTagMinimum > 0 else { return word }
    return word + " \(bookmarkTagMinimum)users入り"
  }

  func appPath(novel: Bool) -> String {
    "/v1/search/" + (sort == .popularPreview ? "popular-preview/" : "")
      + (novel ? "novel" : "illust")
  }

  func appParameters(word: String, novel: Bool) -> [(String, String)] {
    var query = [
      ("filter", "for_ios"), ("word", taggedWord(word)),
      ("include_translated_tag_results", "true"), ("merge_plain_keyword_results", "true"),
    ]
    if sort != .popularPreview { query.append(("sort", sort.rawValue)) }
    if aiVisibility == .exclude { query.append(("search_ai_type", "1")) }
    if match != .partialTag || novel { query.append(("search_target", match.rawValue)) }
    if let startDate { query.append(("start_date", startDate)) }
    if let endDate { query.append(("end_date", endDate)) }
    if let language { query.append(("lang", language)) }
    query += bookmarks.parameters("bookmark_num_min", "bookmark_num_max")
    if hidePotentialViolations { query.append(("include_potential_violation_works", "false")) }
    if novel {
      if let novelGenre { query.append(("genre", String(novelGenre))) }
      query += length.parameters(lengthUnit.rawValue + "_min", lengthUnit.rawValue + "_max")
      if originalOnly { query.append(("is_original_only", "true")) }
      if replaceableOnly { query.append(("is_replaceable_only", "true")) }
    } else {
      if let media { query.append(("content_type", media.rawValue)) }
      if let shape { query.append(("ratio_pattern", shape.rawValue)) }
      if let drawingTool { query.append(("tool", drawingTool)) }
      query += width.parameters("width_min", "width_max")
      query += height.parameters("height_min", "height_max")
    }
    return query
  }

  func webParameters(word: String, page: Int, novel: Bool) -> [(String, String)] {
    var query = [
      ("word", taggedWord(word)), ("p", String(page)), ("mode", "safe"),
      ("order", sort.webValue), ("s_mode", match.webValue),
    ]
    if aiVisibility == .exclude { query.append(("ai_type", "1")) }
    if let startDate { query.append(("scd", startDate)) }
    if let endDate { query.append(("ecd", endDate)) }
    query += bookmarks.parameters("blt", "bgt")
    if novel {
      query.append(("gs", "0"))
      if let language { query.append(("work_lang", language)) }
      if let novelGenre { query.append(("genre", String(novelGenre))) }
      query += length.parameters(lengthUnit.webRange.min, lengthUnit.webRange.max)
      if originalOnly { query.append(("original_only", "1")) }
      if replaceableOnly { query.append(("replaceable_only", "1")) }
    } else {
      query.append(("type", media?.rawValue ?? "all"))
    }
    if hidePotentialViolations { query.append(("dgw", "0")) }
    return query
  }

  func using(category: ArtworkCategory?) -> Self {
    guard media == nil, let category else { return self }
    var adjusted = self
    adjusted.media = category == .manga ? .manga : .illustrationsAndAnimations
    return adjusted
  }
}

extension PixivClient {
  public func searchTags(_ keyword: String, access: PixivAccess) async throws -> [TrendingTag] {
    let word = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !word.isEmpty, word.count <= 100 else { return [] }
    let url = Self.url(
      Self.appHost, path: "/v2/search/autocomplete",
      parameters: [("merge_plain_keyword_results", "true"), ("word", word)])
    let result: AppSearchTags = try await decode(fetch(request(url, access: access)))
    var names = Set<String>()
    return (result.tags ?? result.trend_tags ?? []).compactMap { entry in
      guard let name = entry.tag ?? entry.name, !name.isEmpty, names.insert(name).inserted
      else { return nil }
      return TrendingTag(name: name, translation: entry.translated_name, cover: nil)
    }
  }
}

private struct AppSearchTags: Decodable {
  struct Entry: Decodable {
    let name: String?
    let tag: String?
    let translated_name: String?
  }
  let tags: [Entry]?
  let trend_tags: [Entry]?
}

public struct SearchFacets: Decodable, Sendable {
  public struct Genre: Decodable, Identifiable, Sendable {
    public let id: Int
    public let label: String
  }

  public struct Language: Decodable, Identifiable, Sendable {
    public let code: String
    public let name: String
    public var id: String { code }
  }

  fileprivate struct List<Value: Decodable & Sendable>: Decodable, Sendable {
    let options: [Value]
  }

  fileprivate let tool: List<String>?
  fileprivate let genre: List<Genre>?
  fileprivate let lang: List<Language>?

  public var tools: [String] { tool?.options ?? [] }
  public var genres: [Genre] { genre?.options ?? [] }
  public var languages: [Language] { lang?.options ?? [] }
}

extension PixivClient {
  public func searchFacets(
    _ keyword: String, novel: Bool, access: PixivAccess
  ) async throws -> SearchFacets? {
    struct Response: Decodable {
      let illust: SearchFacets?
      let novel: SearchFacets?
    }
    let url = Self.url(
      Self.appHost, path: "/v1/search/options",
      parameters: [
        ("word", keyword), ("search_target", "partial_match_for_tags"),
        ("merge_plain_keyword_results", "true"), ("include_translated_tag_results", "true"),
      ])
    let result: Response = try await decode(fetch(request(url, access: access)))
    return novel ? result.novel : result.illust
  }
}
