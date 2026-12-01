import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func ugoiraReadsTheDeclaredFrameOrderAndTimingFromZip() async throws {
  let source = PixivClient { request in
    let url = try #require(request.url)
    let data: Data
    if url.host == "app-api.pixiv.net" && url.path == "/v1/ugoira/metadata" {
      #expect(url.query?.contains("illust_id=19") == true)
      #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fake-token")
      data = Data(metadata.utf8)
    } else if url.host == "i.pximg.net" && url.path == "/animation.zip" {
      #expect(request.value(forHTTPHeaderField: "Referer") == "https://www.pixiv.net/")
      #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
      data = try archive()
    } else {
      throw URLError(.unsupportedURL)
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (data, response)
  }
  let access = PixivAccess(token: "fake-token", clientTime: "time", clientHash: "hash")
  let animation = try await source.animation(for: artwork(), access: access)
  #expect(animation.frames.map(\.name) == ["0001.jpg", "0000.jpg"])
  #expect(animation.frames.map(\.data) == [Data("second frame".utf8), Data("first frame".utf8)])
  #expect(abs(animation.duration - 0.4) < 0.0001)
  #expect(animation.frameIndex(at: 0.099) == 0)
  #expect(animation.frameIndex(at: 0.1) == 1)
  #expect(animation.frameIndex(at: 0.39) == 1)
  #expect(animation.frameIndex(at: 0.4) == 0)
  #expect(animation.startTime(for: 1) == 0.1)
}

@Test func ugoiraRejectsDuplicateFramesInvalidNamesMissingFramesAndBadZip() throws {
  let valid = UgoiraFrameDescriptor(file: "0000.jpg", delay: 50)
  #expect(throws: UgoiraError.invalidMetadata) {
    try UgoiraArchive.validate([valid, valid])
  }
  #expect(throws: UgoiraError.invalidMetadata) {
    try UgoiraArchive.validate([UgoiraFrameDescriptor(file: "nested/0000.jpg", delay: 50)])
  }
  #expect(throws: UgoiraError.invalidMetadata) {
    try UgoiraArchive.validate([UgoiraFrameDescriptor(file: "0000.jpg", delay: 0)])
  }
  let bytes = try archive()
  #expect(throws: UgoiraError.invalidArchive) {
    try UgoiraArchive.read(bytes, descriptors: [UgoiraFrameDescriptor(file: "9999.jpg", delay: 50)])
  }
  #expect(throws: UgoiraError.invalidArchive) {
    try UgoiraArchive.read(Data("bad archive".utf8), descriptors: [valid])
  }
}

private func artwork() throws -> Artwork {
  let data = Data(
    #"""
    {"id":19,"title":"Ugoira","creator":"Author","pages":[],"pageCount":1,
     "caption":"","tags":[],"isBookmarked":false,"kind":"ugoira"}
    """#.utf8)
  return try JSONDecoder().decode(Artwork.self, from: data)
}

private let metadata = #"""
  {"ugoira_metadata":{"zip_urls":{"medium":"https://i.pximg.net/animation.zip"},
   "frames":[{"file":"0001.jpg","delay":100},{"file":"0000.jpg","delay":300}]}}
  """#

private func archive() throws -> Data {
  try #require(
    Data(
      base64Encoded:
        "UEsDBBQAAAAIAAAAIQDThc9uDQAAAAsAAAAIAAAAMDAwMC5qcGdLyywqLlFIK0rMTQUAUEsDBBQAAAAIAAAAIQCOSmZ+DgAAAAwAAAAIAAAAMDAwMS5qcGcrTk3Oz0tRSCtKzE0FAFBLAQIUAxQAAAAIAAAAIQDThc9uDQAAAAsAAAAIAAAAAAAAAAAAAACAAQAAAAAwMDAwLmpwZ1BLAQIUAxQAAAAIAAAAIQCOSmZ+DgAAAAwAAAAIAAAAAAAAAAAAAACAATMAAAAwMDAxLmpwZ1BLBQYAAAAAAgACAGwAAABnAAAAAAA="
    ))
}

@Test func motionInterpolationPreservesFrameDurationAndLimitsInsertedFrameRate() {
  #expect(UgoiraFrameTiming.intervals(milliseconds: 11, factor: 4) == [11])
  #expect(UgoiraFrameTiming.intervals(milliseconds: 45, factor: 4) == [22, 23])
  let intervals = UgoiraFrameTiming.intervals(milliseconds: 93, factor: 4)
  #expect(intervals.count == 4)
  #expect(intervals.reduce(0, +) == 93)
  #expect(intervals.allSatisfy { $0 >= 20 })
}
