import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func shaftStickerCatalogPreservesWideIDsAndRestrictsArchiveEntriesToPackPaths() async throws {
  let service = ShaftStickers(transport: PixivClient { request in
    let url = try #require(request.url)
    #expect(url.absoluteString == "https://api.pixshaft.com/f/v1/stickers?type=customized")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    #expect(!request.httpShouldHandleCookies)
    let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(#"""
      {"pkgList":[{"width":64,"path":"emoji/64","size":803,
       "sha256":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"}],
       "groupList":[{"stickerList":[
       {"stickerId":650863185465585230,"name":"smile","media":{"resourceList":[
          {"width":64,"url":"https://fbase.fivedegrees.ai/emoji/64/customized/smile.png"}]}},
       {"stickerId":2,"name":"outside","media":{"resourceList":[
          {"width":64,"url":"https://fbase.fivedegrees.ai/emoji/64/../../private.png"}]}},
       {"stickerId":3,"name":"external","media":{"resourceList":[
          {"width":64,"url":"https://other.test/emoji/64/external.png"}]}},
       {"stickerId":650863185465585230,"name":"duplicate","media":{"resourceList":[
          {"width":64,"url":"https://fbase.fivedegrees.ai/emoji/64/customized/smile.png"}]}}]}]}
      """#.utf8), response)
  })
  let result = try await service.stickers(in: .customized)
  #expect(result.map(\.id) == [650863185465585230])
  #expect(result.first?.name == "smile")
}
