import Foundation
import Observation
import PixShaftCore

@MainActor
@Observable
final class DownloadStore {
  private(set) var downloads: [ArtworkDownload] = []
  private(set) var errorMessage: String?
  private let ledger = ArtworkDownloadLedger(
    directory: URL.applicationSupportDirectory.appending(
      path: "PixShaft/Downloads", directoryHint: .isDirectory))
  private let client = PixivClient()
  @ObservationIgnored var imageRoute = PixivImageRoute.official
  @ObservationIgnored private var worker: Task<Void, Never>?
  @ObservationIgnored private var currentTransfer: Task<Void, Error>?
  @ObservationIgnored private var currentID: Int64?

  func start() async {
    do {
      try await updateList()
      errorMessage = nil
      schedule()
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  func add(_ artwork: Artwork, pages: [ArtworkPage]) async throws {
    try await add(ArtworkDownload(artwork: artwork, pages: pages))
  }

  func add(_ plan: ArtworkDownload) async throws {
    try await ledger.add(plan)
    try await updateList()
    schedule()
  }

  func pause(_ id: Int64) async throws {
    try await ledger.pause(id)
    if currentID == id { currentTransfer?.cancel() }
    try await updateList()
  }

  func resume(_ id: Int64) async throws {
    try await ledger.resume(id)
    try await updateList()
    schedule()
  }

  func remove(_ id: Int64) async throws {
    try await ledger.remove(id)
    if currentID == id { currentTransfer?.cancel() }
    try await updateList()
    schedule()
  }

  func files(for id: Int64) async throws -> [URL] {
    try await ledger.files(for: id)
  }

  func exportArchive(ids: Set<Int64>, template: String, captions: Bool) async throws -> URL {
    let directory = FileManager.default.temporaryDirectory.appending(
      path: "PixShaftExport-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let output = directory.appending(path: "pixshaft-downloads.zip")
    do {
      try await ledger.exportArchive(ids: ids, template: template, captions: captions, to: output)
      try Task.checkCancellation()
      return output
    } catch {
      try? FileManager.default.removeItem(at: directory)
      throw error
    }
  }

  private func updateList() async throws {
    downloads = try await ledger.downloads()
  }

  private func schedule() {
    guard worker == nil, downloads.contains(where: { $0.status == .queued }) else { return }
    worker = Task { await processQueue() }
  }

  private func processQueue() async {
    defer {
      worker = nil
      if errorMessage == nil { schedule() }
    }
    do {
      while let download = try await ledger.claimNext() {
        currentID = download.id
        try await updateList()
        let transfer = Task {
          while let page = await ledger.nextPage(for: download.id) {
            try Task.checkCancellation()
            try await ledger.transfer(page, for: download.id, with: client, route: imageRoute)
            try await updateList()
          }
        }
        currentTransfer = transfer
        do {
          try await transfer.value
        } catch is CancellationError {
          // The user action already changed the durable queue state.
        } catch {
          try await ledger.fail(download.id, message: error.localizedDescription)
        }
        currentTransfer = nil
        currentID = nil
        try await updateList()
      }
    } catch {
      currentTransfer = nil
      currentID = nil
      errorMessage = error.localizedDescription
    }
  }
}
