import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func appArtworkSearchBuildsTheFilterAndPreservesTheCursorAfterHidingBookmarks() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    #expect(url.path == "/v1/search/illust")
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(query.contains(URLQueryItem(name: "search_target", value: "exact_match_for_tags")))
    #expect(query.contains(URLQueryItem(name: "content_type", value: "ugoira")))
    #expect(query.contains(URLQueryItem(name: "ratio_pattern", value: "landscape")))
    #expect(query.contains(URLQueryItem(name: "width_min", value: "1000")))
    #expect(query.contains(URLQueryItem(name: "include_potential_violation_works", value: "false")))
    let body = #"""
      {"illusts":[
        {"id":17,"title":"Saved","x_restrict":0,"is_bookmarked":true,"image_urls":{"medium":"https://i.pximg.net/a.jpg"}},
        {"id":18,"title":"New","x_restrict":0,"is_bookmarked":false,"image_urls":{"medium":"https://i.pximg.net/b.jpg"}}
      ],"next_url":"https://app-api.pixiv.net/v1/search/illust?offset=30"}
      """#
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
  }
  let access = PixivAccess(token: "fake-token", clientTime: "time", clientHash: "hash")
  var options = SearchOptions()
  options.match = .exactTag
  options.media = .animations
  options.shape = .landscape
  options.width.minimum = 1000
  options.hideBookmarked = true
  options.hidePotentialViolations = true
  let batch = try await client.feed(.search("猫", options: options), access: access)
  #expect(batch.items.map(\.id) == [18])
  #expect(batch.next != nil)
}

@Test func guestNovelSearchUsesPublicQueryNamesAndNoAccountHeaders() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    #expect(url.host == "www.pixiv.net")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(query.contains(URLQueryItem(name: "s_mode", value: "s_tc")))
    #expect(query.contains(URLQueryItem(name: "rlt", value: "15")))
    #expect(query.contains(URLQueryItem(name: "scd", value: "2025-07-01")))
    #expect(query.contains(URLQueryItem(name: "blt", value: "10")))
    #expect(query.contains(URLQueryItem(name: "original_only", value: "1")))
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(#"{"error":false,"body":{"novel":{"data":[]}}}"#.utf8), response)
  }
  var options = SearchOptions()
  options.match = .novelText
  options.startDate = "2025-07-01"
  options.lengthUnit = .minutes
  options.length.minimum = 15
  options.bookmarks.minimum = 10
  options.originalOnly = true
  let batch = try await client.novels(.search("猫", options: options))
  #expect(batch.items.isEmpty)
}

@Test func searchAutocompleteDeduplicatesTagsAndFacetsUseTheCorrectContent() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    let body: String
    switch url.path {
    case "/v2/search/autocomplete":
      body = #"{"tags":[{"name":"猫","translated_name":"Cat"},{"tag":"猫"},{"tag":"犬"}]}"#
    case "/v1/search/options":
      body =
        #"{"illust":{"tool":{"options":["Clip Studio Paint"]}},"novel":{"genre":{"options":[{"id":2,"label":"短篇"}]},"lang":{"options":[{"code":"ja","name":"日本語"}]}}}"#
    default: throw URLError(.unsupportedURL)
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
  }
  let access = PixivAccess(token: "fake-token", clientTime: "time", clientHash: "hash")
  let tags = try await client.searchTags("猫", access: access)
  #expect(tags.map(\.name) == ["猫", "犬"])
  #expect(tags.first?.translation == "Cat")
  let facets = try await client.searchFacets("猫", novel: true, access: access)
  #expect(facets?.languages.first?.code == "ja")
  #expect(facets?.genres.first?.label == "短篇")
  #expect(facets?.tools.isEmpty == true)
}

@Test func fallbackLinksKeepSearchTextWithinThePixivTagPath() throws {
  let search = try #require(ArtworkFeed.search("猫/犬 + &", category: .manga).pixivWebURL)
  #expect(search.host == "www.pixiv.net")
  #expect(search.absoluteString.hasSuffix("/%E7%8C%AB%2F%E7%8A%AC%20%2B%20%26/manga"))
  let novel = try #require(NovelFeed.search("tag").pixivWebURL)
  #expect(novel.path == "/tags/tag/novels")
  let ranking = try #require(ArtworkFeed.ranking(.weekly, date: "2025-01-03").pixivWebURL)
  let items = URLComponents(url: ranking, resolvingAgainstBaseURL: false)?.queryItems ?? []
  #expect(items.contains(URLQueryItem(name: "date", value: "20250103")))
}

@Test func popularPreviewsUseThePixivPreviewEndpointAndSearchFilters() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    let params = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    #expect(params.contains(URLQueryItem(name: "word", value: "猫 1000users入り")))
    #expect(params.contains(URLQueryItem(name: "search_ai_type", value: "1")))
    #expect(!params.contains { $0.name == "sort" })
    let body: String
    switch url.path {
    case "/v1/search/popular-preview/illust": body = #"{"illusts":[]}"#
    case "/v1/search/popular-preview/novel": body = #"{"novels":[]}"#
    default: throw URLError(.unsupportedURL)
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
  }
  let access = PixivAccess(token: "fake-token", clientTime: "time", clientHash: "hash")
  var options = SearchOptions()
  options.sort = .popularPreview
  options.bookmarkTagMinimum = 1_000
  options.aiVisibility = .exclude
  _ = try await client.feed(.search("猫", options: options), access: access)
  _ = try await client.novels(.search("猫", options: options), access: access)
  await #expect(throws: PixivError.authenticationRequired) {
    try await client.feed(.search("猫", options: options))
  }
}
