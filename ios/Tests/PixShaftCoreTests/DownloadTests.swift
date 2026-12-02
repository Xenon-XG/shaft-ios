import Foundation
import Testing
import ZIPFoundation

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func downloadCanResumeAfterRelaunchWithoutDownloadingCompletedPagesAgain() async throws {
  let root = temporaryDownloadDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let first = ArtworkDownloadLedger(directory: root)
  let plan = try downloadPlan()
  try await first.add(plan)
  try await first.add(plan)
  let initial = try await first.claimNext()
  #expect(initial?.completedPages == 0)
  let pending = await first.nextPage(for: plan.id)
  let page = try #require(pending)
  try await first.save(testImage, page: page, for: plan.id)

  let relaunched = ArtworkDownloadLedger(directory: root)
  let saved = try await relaunched.downloads()
  #expect(saved.count == 1)
  #expect(saved.first?.status == .queued)
  #expect(saved.first?.completedPages == 1)
  _ = try await relaunched.claimNext()
  let outstanding = await relaunched.nextPage(for: plan.id)
  let secondPage = try #require(outstanding)
  #expect(secondPage.index == 1)
  try await relaunched.save(testImage, page: secondPage, for: plan.id)
  let output = try await relaunched.files(for: plan.id)
  #expect(output.map(\.lastPathComponent) == ["pixiv-24-p1.jpg", "pixiv-24-p2.jpg"])
  #expect(try Data(contentsOf: output[0]) == testImage)
  try await relaunched.remove(plan.id)
  #expect(try await relaunched.downloads().isEmpty)
  #expect(!FileManager.default.fileExists(atPath: output[0].path))
}

@Test func pausedDownloadRejectsAnInFlightWriteButCanResume() async throws {
  let root = temporaryDownloadDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let ledger = ArtworkDownloadLedger(directory: root)
  let plan = try downloadPlan()
  try await ledger.add(plan)
  _ = try await ledger.claimNext()
  let pending = await ledger.nextPage(for: plan.id)
  let page = try #require(pending)
  try await ledger.pause(plan.id)
  await #expect(throws: CancellationError.self) {
    try await ledger.save(testImage, page: page, for: plan.id)
  }
  #expect(try await ledger.claimNext() == nil)
  try await ledger.resume(plan.id)
  #expect(try await ledger.claimNext()?.id == plan.id)
  await #expect(throws: ArtworkDownloadError.invalidImage) {
    try await ledger.save(Data("<html>Access denied</html>".utf8), page: page, for: plan.id)
  }
  try await ledger.fail(plan.id, message: "test failure")
  let failed = try await ledger.downloads().first
  #expect(failed?.status == .failed)
  #expect(failed?.completedPages == 0)
  #expect(failed?.failure == "test failure")
}

@Test func waitingForWiFiKeepsCompletedPagesAndResumesWithoutCellular() async throws {
  let root = temporaryDownloadDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let ledger = ArtworkDownloadLedger(directory: root)
  let plan = try downloadPlan()
  try await ledger.add(plan)
  _ = try await ledger.claimNext()
  let first = await ledger.nextPage(for: plan.id)
  try await ledger.save(testImage, page: #require(first), for: plan.id)

  try await ledger.requeueInterruptedTransfer(plan.id)
  let pending = try await ledger.downloads().first
  #expect(pending?.status == .queued)
  #expect(pending?.completedPages == 1)
  #expect(pending?.failure == nil)
  _ = try await ledger.claimNext()
  try await ledger.pause(plan.id)
  try await ledger.requeueInterruptedTransfer(plan.id)
  #expect(try await ledger.claimNext() == nil)

  try await ledger.resume(plan.id)
  _ = try await ledger.claimNext()
  let second = await ledger.nextPage(for: plan.id)
  let page = try #require(second)
  #expect(page.index == 1)
  let client = PixivClient { request in
    let url = try #require(request.url)
    #expect(url.lastPathComponent == "raw2.jpg")
    #expect(!request.allowsCellularAccess)
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (testImage, response)
  }
  try await ledger.transfer(page, for: plan.id, with: client, allowsCellularAccess: false)
  try await ledger.requeueInterruptedTransfer(plan.id)
  #expect(try await ledger.downloads().first?.status == .complete)
}

@Test func downloadPlanRequiresEveryOriginalAndThePixivCDN() throws {
  let artwork = try artworkForDownload()
  #expect(throws: ArtworkDownloadError.originalsUnavailable) {
    try ArtworkDownload(artwork: artwork, pages: Array(artwork.pages.prefix(1)))
  }
  let page = try #require(artwork.pages.first)
  let wrong = ArtworkPage(
    image: page.image, original: URL(string: "https://example.test/raw.jpg"),
    width: nil, height: nil)
  #expect(throws: ArtworkDownloadError.originalsUnavailable) {
    try ArtworkDownload(artwork: artwork, pages: [page, wrong])
  }
}

@Test func downloadedOriginalsSupplementMissingPagesInOriginalOrder() throws {
  let artwork = try artworkForDownload()
  let download = try downloadPlan()
  let offline = download.pages(supplementing: [], expectedCount: 2)
  #expect(offline.map(\.image) == download.originals)
  #expect(offline.compactMap(\.original) == download.originals)

  let first = try #require(artwork.pages.first)
  let preview = ArtworkPage(image: first.image, original: first.original, width: 600, height: 403)
  let second = try #require(offline.last)
  #expect(download.pages(supplementing: [preview], expectedCount: 2) == [preview, second])
  #expect(download.pages(supplementing: artwork.pages, expectedCount: 2) == artwork.pages)
  #expect(download.pages(supplementing: [preview], expectedCount: 3) == [preview])
}

private let testImage = Data([0xFF, 0xD8, 0xFF, 0xD9])

private func downloadPlan() throws -> ArtworkDownload {
  let artwork = try artworkForDownload()
  return try ArtworkDownload(artwork: artwork, pages: artwork.pages)
}

private func artworkForDownload() throws -> Artwork {
  try JSONDecoder().decode(
    Artwork.self,
    from: Data(
      #"""
      {"id":24,"title":"Artwork","creator":"Creator","pageCount":2,"caption":"First<br>Second &amp; third","tags":[],"isBookmarked":false,
       "pages":[
         {"image":"https://i.pximg.net/preview1.jpg","original":"https://i.pximg.net/raw1.jpg"},
         {"image":"https://i.pximg.net/preview2.jpg","original":"https://i.pximg.net/raw2.jpg"}
       ]}
      """#.utf8))
}

private func temporaryDownloadDirectory() -> URL {
  FileManager.default.temporaryDirectory.appendingPathComponent(
    "PixShaftDownloads-\(UUID().uuidString)")
}

@Test func interruptedImageContinuesFromSavedBytesAndFinishesWithoutMixingVersions() async throws {
  let root = temporaryDownloadDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let plan = try downloadPlan()
  let ledger = ArtworkDownloadLedger(directory: root)
  try await ledger.add(plan)
  _ = try await ledger.claimNext()
  let current = await ledger.nextPage(for: plan.id)
  let page = try #require(current)

  let firstBytes = Data([0xFF, 0xD8, 0xFF, 0xDB])
  let lastBytes = Data([0xA0, 0xB0, 0xFF, 0xD9])
  let interrupted = PixivClient { request in
    let url = try #require(request.url)
    if request.value(forHTTPHeaderField: "Range")?.hasPrefix("bytes=0-") == true {
      #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
      #expect(request.value(forHTTPHeaderField: "Referer") == "https://www.pixiv.net/")
      return try partialResponse(url, bytes: firstBytes, range: "bytes 0-3/8", etag: #""old""#)
    }
    #expect(request.value(forHTTPHeaderField: "Range")?.hasPrefix("bytes=4-") == true)
    throw URLError(.networkConnectionLost)
  }
  await #expect(throws: URLError.self) {
    try await ledger.transfer(page, for: plan.id, with: interrupted)
  }
  #expect(try await ledger.downloads().first?.completedPages == 0)

  let reopened = ArtworkDownloadLedger(directory: root)
  _ = try await reopened.claimNext()
  let remainder = PixivClient { request in
    let url = try #require(request.url)
    #expect(request.value(forHTTPHeaderField: "Range")?.hasPrefix("bytes=4-") == true)
    #expect(request.value(forHTTPHeaderField: "If-Range") == #""old""#)
    return try partialResponse(url, bytes: lastBytes, range: "bytes 4-7/8", etag: #""old""#)
  }
  try await reopened.transfer(page, for: plan.id, with: remainder)
  let pending = await reopened.nextPage(for: plan.id)
  let nextPage = try #require(pending)
  try await reopened.save(testImage, page: nextPage, for: plan.id)
  let files = try await reopened.files(for: plan.id)
  #expect(try Data(contentsOf: files[0]) == firstBytes + lastBytes)
}

@Test func changingImageValidatorRestartsWithACompleteImage() async throws {
  let root = temporaryDownloadDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let plan = try downloadPlan()
  let ledger = ArtworkDownloadLedger(directory: root)
  try await ledger.add(plan)
  _ = try await ledger.claimNext()
  let current = await ledger.nextPage(for: plan.id)
  let page = try #require(current)
  let updatedImage = Data([0xFF, 0xD8, 0xFF, 0x41, 0xFF, 0xD9])
  let client = PixivClient { request in
    let url = try #require(request.url)
    if let range = request.value(forHTTPHeaderField: "Range") {
      if range.hasPrefix("bytes=0-") {
        return try partialResponse(url, bytes: testImage, range: "bytes 0-3/8", etag: #""before""#)
      }
      #expect(range.hasPrefix("bytes=4-"))
      #expect(request.value(forHTTPHeaderField: "If-Range") == #""before""#)
      return try partialResponse(url, bytes: testImage, range: "bytes 4-7/8", etag: #""after""#)
    }
    #expect(request.value(forHTTPHeaderField: "If-Range") == nil)
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (updatedImage, response)
  }
  try await ledger.transfer(page, for: plan.id, with: client)
  let pending = await ledger.nextPage(for: plan.id)
  let nextPage = try #require(pending)
  try await ledger.save(testImage, page: nextPage, for: plan.id)
  let files = try await ledger.files(for: plan.id)
  #expect(try Data(contentsOf: files[0]) == updatedImage)
}

private func partialResponse(
  _ url: URL, bytes: Data, range: String, etag: String
) throws -> (Data, URLResponse) {
  let response = try #require(
    HTTPURLResponse(
      url: url, statusCode: 206, httpVersion: nil,
      headerFields: ["Content-Range": range, "ETag": etag]))
  return (bytes, response)
}

@Test func archiveExportsStableSafeNamesAndCaptionsWithoutChangingOfflineFiles() async throws {
  let root = temporaryDownloadDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let ledger = ArtworkDownloadLedger(directory: root)
  let plan = try downloadPlan()
  try await ledger.add(plan)
  _ = try await ledger.claimNext()
  let output = root.appending(path: "selected.zip")

  await #expect(throws: ArtworkDownloadError.incomplete) {
    try await ledger.exportArchive(ids: [plan.id], template: "{title}", captions: true, to: output)
  }
  for _ in 0..<plan.pageCount {
    let current = await ledger.nextPage(for: plan.id)
    let page = try #require(current)
    try await ledger.save(testImage, page: page, for: plan.id)
  }
  let originals = try await ledger.files(for: plan.id)
  try await ledger.exportArchive(
    ids: [plan.id], template: "../{title}/", captions: true, to: output)
  let archive = try Archive(url: output, accessMode: .read)
  let entries = Array(archive)
  #expect(
    entries.map(\.path) == [
      "24 - Artwork/-Artwork-.jpg", "24 - Artwork/-Artwork--2.jpg", "24 - Artwork/caption.txt",
    ])
  let captionEntry = try #require(entries.last)
  var caption = Data()
  _ = try archive.extract(captionEntry, consumer: { caption.append($0) })
  #expect(String(decoding: caption, as: UTF8.self).contains("First\nSecond & third"))
  #expect(try await ledger.files(for: plan.id) == originals)
}

@Test func folderExportCopiesSelectedImagesWithoutReplacingExistingFiles() async throws {
  let root = temporaryDownloadDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let destination = root.appending(path: "Files", directoryHint: .isDirectory)
  try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
  let existing = destination.appending(path: "keep.txt")
  let originalText = Data("Keep this file".utf8)
  try originalText.write(to: existing)
  let ledger = ArtworkDownloadLedger(directory: root.appending(path: "Downloads"))
  let plan = try downloadPlan()
  try await ledger.add(plan)
  _ = try await ledger.claimNext()
  await #expect(throws: ArtworkDownloadError.incomplete) {
    _ = try await ledger.exportFolder(
      ids: [plan.id], template: "{title}", captions: true, inside: destination)
  }
  for _ in 0..<plan.pageCount {
    let pending = await ledger.nextPage(for: plan.id)
    let page = try #require(pending)
    try await ledger.save(testImage, page: page, for: plan.id)
  }
  let first = try await ledger.exportFolder(
    ids: [plan.id], template: "../{title}/", captions: true, inside: destination)
  let second = try await ledger.exportFolder(
    ids: [plan.id], template: "../{title}/", captions: false, inside: destination)
  #expect(first != second)
  let firstWork = first.appending(path: "24 - Artwork")
  let secondWork = second.appending(path: "24 - Artwork")
  #expect(try Data(contentsOf: firstWork.appending(path: "-Artwork-.jpg")) == testImage)
  #expect(try Data(contentsOf: firstWork.appending(path: "-Artwork--2.jpg")) == testImage)
  let caption = try String(contentsOf: firstWork.appending(path: "caption.txt"), encoding: .utf8)
  #expect(caption.contains("First\nSecond & third"))
  #expect(!FileManager.default.fileExists(atPath: secondWork.appending(path: "caption.txt").path))
  #expect(try Data(contentsOf: existing) == originalText)
  #expect(try await ledger.files(for: plan.id).count == 2)
}

@Test func aria2ReceivesExplicitJobsWithASecretAndThePixivImageReferer() async throws {
  let plan = try downloadPlan()
  let job = try #require(plan.aria2Jobs(template: "{id}-p{page}").first)
  let transport = PixivClient { request in
    let endpoint = try #require(request.url)
    #expect(endpoint.absoluteString == "https://nas.example.test:6800/jsonrpc")
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
    let data = try #require(request.httpBody)
    let rpc = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(rpc["method"] as? String == "aria2.addUri")
    let id = try #require(rpc["id"] as? String)
    let values = try #require(rpc["params"] as? [Any])
    #expect(values.count == 3)
    #expect(values.first as? String == "token:example-token")
    #expect(values.dropFirst().first as? [String] == ["https://i.pixiv.re/raw1.jpg"])
    let options = try #require(values.last as? [String: Any])
    #expect(options["out"] as? String == "24-p1.jpg")
    #expect(options["header"] as? [String] == ["Referer: https://www.pixiv.net/"])
    let response = try #require(
      HTTPURLResponse(url: endpoint, statusCode: 200, httpVersion: nil, headerFields: nil))
    let result = try JSONSerialization.data(withJSONObject: ["id": id, "result": "a1234"])
    return (result, response)
  }
  let client = try #require(
    Aria2Client(endpoint: "https://nas.example.test:6800/", client: transport))
  #expect(try await client.enqueue(job, token: "example-token", imageRoute: .pixivRe) == "a1234")
  #expect(Aria2Client(endpoint: "http://nas.local:6800") != nil)
  #expect(Aria2Client(endpoint: "http://nas.example.test:6800") == nil)
}
