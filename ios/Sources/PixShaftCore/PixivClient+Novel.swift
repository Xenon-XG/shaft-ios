import Foundation

extension PixivClient {
  public func novels(
    _ feed: NovelFeed, cursor: PageCursor? = nil, access: PixivAccess? = nil
  ) async throws -> FeedBatch<Novel> {
    guard let access else {
      if case .search(let word, let options) = feed {
        return try await searchWebNovels(word, options: options, cursor: cursor)
      }
      throw PixivError.authenticationRequired
    }
    if case .series(let series) = feed {
      return try await novelSeries(series, cursor: cursor, access: access).episodes
    }
    let (path, parameters) = appNovelFeed(feed)
    let url = try appPageURL(path: path, parameters: parameters, cursor: cursor)
    let response: AppNovels = try await decode(fetch(request(url, access: access)))
    let batch = FeedBatch(
      items: response.novels.compactMap(\.novel), next: nextAppPage(response.next_url, after: url))
    if case .search(_, let options) = feed, options.hideBookmarked {
      return batch.filtering { !$0.isBookmarked }
    }
    return batch
  }

  public func novel(id: Int64, access: PixivAccess? = nil) async throws -> Novel {
    guard id > 0 else { throw PixivError.invalidURL }
    guard let access else {
      return try await webNovel(id: id).novel(id: id)
    }
    let url = Self.url(
      Self.appHost, path: "/v2/novel/detail", parameters: [("novel_id", String(id))])
    let result: AppNovelDetail = try await decode(fetch(request(url, access: access)))
    guard result.novel.id == id, let novel = result.novel.novel else {
      throw PixivError.unavailable
    }
    return novel
  }

  public func novelDocument(
    for novel: Novel, access: PixivAccess? = nil
  ) async throws -> NovelDocument {
    guard let access else {
      return try await webNovel(id: novel.id).document(id: novel.id)
    }
    let url = Self.url(
      Self.appHost, path: "/webview/v2/novel", parameters: [("id", String(novel.id))])
    var request = request(url, access: access)
    request.setValue("text/html", forHTTPHeaderField: "Accept")
    let data = try await fetch(request)
    return try NovelWebView.document(from: data, id: novel.id)
  }

  public func setNovelBookmark(
    _ bookmarked: Bool, novelID: Int64, access: PixivAccess
  ) async throws {
    guard novelID > 0 else { throw PixivError.invalidURL }
    let path = bookmarked ? "/v2/novel/bookmark/add" : "/v1/novel/bookmark/delete"
    var parameters = [("novel_id", String(novelID))]
    if bookmarked { parameters.append(("restrict", "private")) }
    var request = request(Self.url(Self.appHost, path: path), access: access)
    Self.setForm(parameters, on: &request)
    _ = try await fetch(request)
  }

  func appNovelFeed(_ feed: NovelFeed) -> (String, [(String, String)]) {
    switch feed {
    case .recommendations:
      return (
        "/v1/novel/recommended",
        [
          ("filter", "for_ios"), ("include_privacy_policy", "true"),
          ("include_ranking_novels", "false"),
        ]
      )
    case .latest:
      return ("/v1/novel/new", [("filter", "for_ios")])
    case .ranking(let mode, let date):
      return ("/v1/novel/ranking", rankingParameters(mode: mode.appMode, date: date))
    case .search(let word, let options):
      return ("/v1/search/novel", options.appParameters(word: word, novel: true))
    case .bookmarks(let userID, let isPrivate):
      return (
        "/v1/user/bookmarks/novel",
        [
          ("filter", "for_ios"), ("user_id", String(userID)),
          ("restrict", isPrivate ? "private" : "public"),
        ]
      )
    case .series(let series):
      return ("/v2/novel/series", [("series_id", String(series.id))])
    case .creator(let id):
      return ("/v1/user/novels", [("user_id", String(id))])
    case .following(let visibility):
      return ("/v1/novel/follow", [("restrict", visibility.rawValue)])
    }
  }

  private func searchWebNovels(
    _ word: String, options: SearchOptions, cursor: PageCursor?
  ) async throws -> FeedBatch<Novel> {
    let page = try webPage(cursor)
    let result: WebNovels = try await webBody(
      "/ajax/search/novels/\(Self.encode(word))",
      parameters: options.webParameters(word: word, page: page, novel: true))
    let section = result.novel
    let lastPage = section.lastPage ?? ((max(section.total ?? 0, 1) - 1) / 60 + 1)
    let next: PageCursor? = !section.data.isEmpty && page < lastPage ? .web(page + 1) : nil
    return FeedBatch(items: section.data.compactMap(\.novel), next: next)
  }

  private func webNovel(id: Int64) async throws -> WebNovelDetail {
    try await webBody("/ajax/novel/\(id)", parameters: [("lang", "zh")])
  }
}

enum NovelWebView {
  private struct Payload: Decodable {
    struct Body: Decodable {
      let id: WireID?
      let text: String?
      let images: [String: NovelWireImage]?
      let seriesNavigation: NovelWireNavigation?
    }

    let novel: Body
  }

  static func document(from data: Data, id: Int64) throws -> NovelDocument {
    guard let html = String(data: data, encoding: .utf8),
      let anchor = html.range(
        of: #"Object\.defineProperty\(\s*window\s*,\s*['"]pixiv['"]\s*,\s*\{\s*value\s*:\s*(?=\{)"#,
        options: .regularExpression),
      let json = jsonObject(in: html[anchor.upperBound...])
    else { throw PixivError.unexpectedResponse }
    let payload = try? JSONDecoder().decode(Payload.self, from: json)
    guard let novel = payload?.novel, novel.id?.value == id,
      let text = novel.text, !text.isEmpty
    else { throw PixivError.unexpectedResponse }
    return NovelDocument(
      text: text, imageURLs: novelImageURLs(from: novel.images),
      previousID: novel.seriesNavigation?.prevNovel?.validID,
      nextID: novel.seriesNavigation?.nextNovel?.validID)
  }

  // The page contains a JSON object with optional trailing commas in the JavaScript wrapper.
  private static func jsonObject(in source: Substring) -> Data? {
    var result = Data()
    var depth = 0
    var quoted = false
    var escaped = false
    for byte in source.utf8 {
      if quoted {
        if escaped {
          escaped = false
        } else if byte == 92 {
          escaped = true
        } else if byte == 34 {
          quoted = false
        }
      } else {
        switch byte {
        case 34:
          quoted = true
        case 123, 91:
          depth += 1
        case 125, 93:
          depth -= 1
          if let index = result.lastIndex(where: { ![9, 10, 13, 32].contains($0) }),
            result[index] == 44
          {
            result.remove(at: index)
          }
        default:
          break
        }
      }
      result.append(byte)
      if depth == 0 { return result }
    }
    return nil
  }
}
