import Foundation
import Network
import Observation
import PixShaftCore

@MainActor
@Observable
final class DownloadStore {
  private static let wifiOnlyKey = "download.wifiOnly.v1"
  private(set) var downloads: [ArtworkDownload] = []
  private(set) var errorMessage: String?
  var wifiOnly = UserDefaults.standard.bool(forKey: DownloadStore.wifiOnlyKey) {
    didSet {
      guard oldValue != wifiOnly else { return }
      UserDefaults.standard.set(wifiOnly, forKey: Self.wifiOnlyKey)
      if wifiOnly { currentTransfer?.cancel() }
      schedule()
    }
  }
  private var wifiAvailable = false
  var waitingForWiFi: Bool { wifiOnly && !wifiAvailable }
  private let ledger = ArtworkDownloadLedger(
    directory: URL.applicationSupportDirectory.appending(
      path: "PixShaft/Downloads", directoryHint: .isDirectory))
  private let client = PixivClient()
  @ObservationIgnored var imageRoute = PixivImageRoute.official
  @ObservationIgnored private var worker: Task<Void, Never>?
  @ObservationIgnored private var currentTransfer: Task<Void, Error>?
  @ObservationIgnored private var currentID: Int64?
  @ObservationIgnored private var wifiMonitor: NWPathMonitor?

  func start() async {
    monitorWiFi()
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

  func apply(_ action: DownloadQueueAction, to ids: Set<Int64>) async throws {
    try await ledger.apply(action, to: ids)
    if action == .pause, let currentID, ids.contains(currentID) { currentTransfer?.cancel() }
    try await updateList()
    schedule()
  }

  func remove(_ ids: Set<Int64>, matching filter: DownloadFilter) async throws {
    do {
      try await ledger.remove(ids, matching: filter)
    } catch {
      await start()
      throw error
    }
    if let currentID, ids.contains(currentID), filter.includes(.downloading) {
      currentTransfer?.cancel()
    }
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

  func exportFolder(
    ids: Set<Int64>, template: String, captions: Bool, inside directory: URL
  ) async throws -> URL {
    let access = directory.startAccessingSecurityScopedResource()
    defer { if access { directory.stopAccessingSecurityScopedResource() } }
    return try await ledger.exportFolder(ids: ids, template: template, captions: captions, inside: directory)
  }

  private func updateList() async throws {
    downloads = try await ledger.downloads()
  }

  private func monitorWiFi() {
    guard wifiMonitor == nil else { return }
    let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
    wifiMonitor = monitor
    monitor.pathUpdateHandler = { [weak self] path in
      let connected = path.status == .satisfied
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.wifiAvailable = connected
        if self.waitingForWiFi { self.currentTransfer?.cancel() }
        self.schedule()
      }
    }
    monitor.start(queue: DispatchQueue(label: "org.pixshaft.ios.download-wifi"))
  }

  private func schedule() {
    guard !waitingForWiFi, worker == nil, downloads.contains(where: { $0.status == .queued })
    else { return }
    worker = Task { await processQueue() }
  }

  private func processQueue() async {
    defer {
      worker = nil
      if errorMessage == nil { schedule() }
    }
    do {
      while !waitingForWiFi, let download = try await ledger.claimNext() {
        currentID = download.id
        try await updateList()
        let transfer = Task {
          while let page = await ledger.nextPage(for: download.id) {
            try Task.checkCancellation()
            guard !waitingForWiFi else { throw CancellationError() }
            try await ledger.transfer(
              page, for: download.id, with: client, route: imageRoute, allowsCellularAccess: !wifiOnly)
            try await updateList()
          }
        }
        currentTransfer = transfer
        do {
          try await transfer.value
        } catch {
          if transfer.isCancelled || waitingForWiFi || error is CancellationError {
            try await ledger.requeueInterruptedTransfer(download.id)
          } else {
            try await ledger.fail(download.id, message: error.localizedDescription)
          }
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
