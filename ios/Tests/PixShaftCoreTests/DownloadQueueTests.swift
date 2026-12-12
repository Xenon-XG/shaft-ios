import Foundation
import Testing
@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func downloadSearchScopesActionsAndExportsEveryPageInOrder() throws {
  let items = try [queueItem(81), queueItem(82, status: .failed), queueItem(83, status: .paused)]
  let matching = DownloadQueueResults(downloads: items, query: "  artIST ", filter: .all)
  #expect(DownloadQueueResults(downloads: items, query: " ", filter: .all).restrictedIDs == nil)
  #expect(matching.restrictedIDs == [81, 82, 83])
  #expect(matching.count(.all) == 3)
  #expect(matching.targets(for: .pause) == [81])
  #expect(matching.targets(for: .retry) == [82])
  #expect(matching.targets(for: .resume) == [83])
  let filtered = DownloadQueueResults(downloads: items, query: "海边", filter: .failed)
  #expect(filtered.restrictedIDs == [82])
  #expect(filtered.count(.paused) == 1)
  #expect(filtered.targets(for: .pause).isEmpty)
  #expect(filtered.originalLinks == "https://i.pximg.net/82-1.jpg\nhttps://i.pximg.net/82-2.jpg")
  #expect(DownloadQueueResults(downloads: items, query: "83", filter: .all).items.map(\.id) == [83])
  #expect(DownloadQueueResults(downloads: items, query: "82", filter: .complete).items.isEmpty)
}

@Test func downloadBatchPauseRejectsLateTransferAndKeepsRetrySeparate() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let ledger = ArtworkDownloadLedger(directory: root)
  for id in 1...4 { try await ledger.add(queueItem(Int64(id))) }
  _ = try await ledger.claimNext()
  try await ledger.fail(1, message: "network")
  _ = try await ledger.claimNext()
  let first = try #require(await ledger.nextPage(for: 2))
  let image = Data([0xFF, 0xD8, 0xFF, 0xD9])
  try await ledger.save(image, page: first, for: 2)
  let next = try #require(await ledger.nextPage(for: 2))
  let client = PixivClient { request in
    try await ledger.apply(.pause, to: [1, 2, 3])
    let url = try #require(request.url)
    return (image, try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)))
  }
  await #expect(throws: CancellationError.self) {
    try await ledger.transfer(next, for: 2, with: client)
  }
  try await ledger.requeueInterruptedTransfer(2)
  let reopened = ArtworkDownloadLedger(directory: root)
  let paused = try await reopened.downloads()
  #expect(paused.map(\.status) == [.failed, .paused, .paused, .queued])
  #expect(paused[1].completedPages == 1)
  try await reopened.apply(.resume, to: [1, 2, 3])
  #expect(try await reopened.downloads().first?.failure == "network")
  #expect(try await reopened.claimNext()?.id == 2)
  #expect(await reopened.nextPage(for: 2)?.index == 1)
  try await reopened.apply(.retry, to: [1, 2, 3])
  let retried = try await reopened.downloads()
  #expect(retried.map(\.status) == [.queued, .downloading, .queued, .queued])
  #expect(retried[0].failure == nil)
}

@Test func downloadCleanupRecoversInterruptedRemovalAndRechecksStatus() async throws {
  let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  let manager = FileManager.default
  defer { try? manager.removeItem(at: root) }
  let ledger = ArtworkDownloadLedger(directory: root)
  for id in 1...3 {
    try await ledger.add(queueItem(Int64(id)))
    let item = try #require(try await ledger.claimNext())
    while let page = await ledger.nextPage(for: item.id) {
      try await ledger.save(Data([0xFF, 0xD8, 0xFF]), page: page, for: item.id)
    }
  }
  try await ledger.add(queueItem(4, status: .failed))
  try await ledger.resume(4)
  let staging = root.appending(path: ".removing")
  try manager.createDirectory(at: staging, withIntermediateDirectories: false)
  try manager.moveItem(at: root.appending(path: "1"), to: staging.appending(path: "1"))
  let reopened = ArtworkDownloadLedger(directory: root)
  #expect(try await reopened.files(for: 1).count == 2)
  #expect(!manager.fileExists(atPath: staging.path))
  try await reopened.remove([4], matching: .failed)
  try await reopened.remove([1, 2, 4], matching: .complete)
  let persisted = ArtworkDownloadLedger(directory: root)
  #expect(try await persisted.downloads().map(\.id) == [3, 4])
  #expect(try await persisted.files(for: 3).count == 2)
  for id in ["1", "2", ".removing"] {
    #expect(!manager.fileExists(atPath: root.appending(path: id).path))
  }
}

private func queueItem(_ id: Int64, status: ArtworkDownload.Status = .queued) throws -> ArtworkDownload {
  let json = """
    {"id":\(id),"title":"海边 \(id)","creator":"Artist","status":"\(status.rawValue)","completedPages":0,
     "originals":["https://i.pximg.net/\(id)-1.jpg","https://i.pximg.net/\(id)-2.jpg"]}
    """
  return try JSONDecoder().decode(ArtworkDownload.self, from: Data(json.utf8))
}
