import BackgroundTasks
import CryptoKit
import Foundation
import Observation
import PixShaftCore
import UIKit

struct SavedWebDAVConnection: Equatable {
  let location: WebDAVLocation
  let username: String

  init?(endpoint: String, folder: String, username: String) {
    let name = username.trimmingCharacters(in: .whitespacesAndNewlines)
    guard let location = WebDAVLocation(endpoint: endpoint, folder: folder),
      !name.contains(":"), name.rangeOfCharacter(from: .controlCharacters) == nil
    else { return nil }
    self.location = location
    self.username = name
  }

  var credentialAccount: String { location.root.absoluteString + "\n" + username }

  private static let storage = "webDAV.connection.v2"

  static func stored() -> Self? {
    let defaults = UserDefaults.standard
    if let fields = defaults.dictionary(forKey: storage) as? [String: String],
      let endpoint = fields["endpoint"], let folder = fields["folder"], let username = fields["username"]
    {
      return Self(endpoint: endpoint, folder: folder, username: username)
    }
    return Self(
      endpoint: defaults.string(forKey: "webDAV.endpoint.v1") ?? "",
      folder: defaults.string(forKey: "webDAV.folder.v1") ?? "Shaft",
      username: defaults.string(forKey: "webDAV.username.v1") ?? "")
  }

  func save() {
    UserDefaults.standard.set(
      ["endpoint": location.root.absoluteString, "folder": location.folder, "username": username],
      forKey: Self.storage)
  }
}

@MainActor
@Observable
final class WebDAVAutomaticBackup {
  nonisolated static let identifier = "org.pixshaft.ios.webdav-backup"
  private static let enabledKey = "webDAV.automatic.v1"
  private static let revisionKey = "webDAV.backupRevision.v1"
  private static let messageKey = "webDAV.backupStatus.v1"
  private static let dateKey = "webDAV.backupDate.v1"

  let preferences = AppPreferences()
  let library = LibraryStore()
  let synonyms = TagSynonymStore()
  let history = HistoryStore()
  let artists = PinnedArtistStore()
  let searches = SearchLibrary()

  private(set) var connection = SavedWebDAVConnection.stored()
  private(set) var uploading = false
  private(set) var lastMessage = UserDefaults.standard.string(forKey: WebDAVAutomaticBackup.messageKey)
  private(set) var lastDate = UserDefaults.standard.object(forKey: WebDAVAutomaticBackup.dateKey) as? Date
  private(set) var schedulingError: String?
  private(set) var savedCollections: [ShaftSavedCollection] = []
  var enabled = UserDefaults.standard.bool(forKey: WebDAVAutomaticBackup.enabledKey) {
    didSet {
      guard oldValue != enabled else { return }
      scheduleRevision &+= 1
      UserDefaults.standard.set(enabled, forKey: Self.enabledKey)
      if enabled {
        schedule()
      } else {
        BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.identifier)
        work?.cancel()
        schedulingError = nil
      }
    }
  }

  @ObservationIgnored private var checkingSchedule = false
  @ObservationIgnored private var scheduleRevision = 0
  @ObservationIgnored private var work: Task<Void, Never>?

  private let collectionsFile = URL.applicationSupportDirectory.appending(path: "PixShaft/SavedCollections.json")

  func loadCollections() throws {
    do {
      savedCollections = try JSONDecoder().decode([ShaftSavedCollection].self, from: Data(contentsOf: collectionsFile))
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      savedCollections = []
    }
  }

  func replaceCollections(_ collections: [ShaftSavedCollection]) throws {
    try FileManager.default.createDirectory(at: collectionsFile.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(collections).write(to: collectionsFile, options: .atomic)
    savedCollections = collections
  }

  func mergeCollections(_ collections: [ShaftSavedCollection]) throws {
    try loadCollections()
    try replaceCollections(ShaftSavedCollection.merge(savedCollections, with: collections))
  }

  func saveConnection(_ connection: SavedWebDAVConnection, password: String) throws {
    try EndpointKeychain.write(password, service: .webDAV, account: connection.credentialAccount)
    connection.save()
    if self.connection != connection {
      UserDefaults.standard.removeObject(forKey: Self.revisionKey)
      UserDefaults.standard.removeObject(forKey: Self.dateKey)
      UserDefaults.standard.removeObject(forKey: Self.messageKey)
      lastDate = nil
      lastMessage = nil
    }
    self.connection = connection
    work?.cancel()
    schedule()
  }

  func restore(_ backup: ShaftBackup) async throws {
    if let records = backup.history { try await history.merge(records) }
    if let pinned = backup.pinnedArtists { try artists.merge(pinned) }
    if let keywords = backup.searches { try searches.merge(keywords) }
    if let collections = backup.savedCollections, !collections.isEmpty { try mergeCollections(collections) }
    if let saved = backup.readLater {
      try library.merge(artworks: saved.artworks, novels: saved.novels)
    }
    if let dictionary = backup.synonyms {
      try await synonyms.restore(dictionary)
    }
    if let filter = backup.contentFilter {
      preferences.filter.mergeBlocklist(filter)
      // Older iOS exports stored this option in the filter alongside a native accent.
      if backup.preferences?.accent != nil { preferences.filter.aiVisibility = filter.aiVisibility }
    }
    if let settings = backup.preferences {
      if let appearance = settings.appearance.flatMap(AppAppearance.init(rawValue:)) {
        preferences.appearance = appearance
      }
      if let accent = settings.accent.flatMap(AppAccent.init(rawValue:)) { preferences.accent = accent }
      if let layout = settings.galleryLayout.flatMap(GalleryLayout.init(rawValue:)) {
        preferences.galleryLayout = layout
      }
      if let columns = settings.galleryColumns, (2...4).contains(columns) {
        preferences.galleryColumns = columns
      }
      if let twoPane = settings.tabletTwoPane { preferences.tabletTwoPane = twoPane }
      if let captureHistory = settings.recordHistory {
        UserDefaults.standard.set(captureHistory, forKey: "recordBrowsingHistory.v1")
      }
      if let aiVisibility = settings.aiVisibility { preferences.filter.aiVisibility = aiVisibility }
    }
  }

  func snapshot(includeHistory: Bool) async throws -> ShaftBackup {
    try loadCollections()
    return ShaftBackup(
      preferences: .init(
        appearance: preferences.appearance.rawValue, accent: preferences.accent.rawValue,
        tabletTwoPane: preferences.tabletTwoPane,
        recordHistory: UserDefaults.standard.object(forKey: "recordBrowsingHistory.v1") as? Bool ?? true,
        galleryLayout: preferences.galleryLayout.rawValue, galleryColumns: preferences.galleryColumns,
        aiVisibility: preferences.filter.aiVisibility),
      contentFilter: preferences.filter, pinnedArtists: artists.artists, searches: try searches.backupSnapshot(),
      history: includeHistory ? try await history.snapshot() : nil,
      savedCollections: savedCollections.isEmpty ? nil : savedCollections,
      readLater: ShaftReadLaterBackup(artworks: library.artworks, novels: library.novels),
      synonyms: try await synonyms.customSnapshot())
  }

  func uploadManually(with client: WebDAVBackupClient, includeHistory: Bool) async throws {
    guard !uploading else { throw ActiveUpload() }
    uploading = true
    defer { uploading = false }
    _ = try await client.upload(snapshot(includeHistory: includeHistory))
  }

  func schedule() {
    guard enabled, connection != nil, !checkingSchedule else { return }
    checkingSchedule = true
    let revision = scheduleRevision
    BGTaskScheduler.shared.getPendingTaskRequests { [weak self] requests in
      let pending = requests.contains { $0.identifier == Self.identifier }
      Task { @MainActor [weak self] in
        guard let self else { return }
        self.checkingSchedule = false
        guard revision == self.scheduleRevision else {
          self.schedule()
          return
        }
        guard self.enabled, self.connection != nil else { return }
        self.schedulingError = nil
        guard !pending else { return }
        let request = BGProcessingTaskRequest(identifier: Self.identifier)
        request.earliestBeginDate = Date.now.addingTimeInterval(24 * 60 * 60)
        request.requiresNetworkConnectivity = true
        do {
          try BGTaskScheduler.shared.submit(request)
        } catch {
          self.schedulingError = "iOS 暂时无法安排后台备份（\(error.localizedDescription)）。"
        }
      }
    }
  }

  func handle(_ task: BGProcessingTask) {
    schedule()
    guard work == nil else {
      task.setTaskCompleted(success: false)
      return
    }
    let job = Task {
      let success = await run()
      task.expirationHandler = nil
      task.setTaskCompleted(success: success)
      work = nil
    }
    work = job
    task.expirationHandler = { job.cancel() }
  }

  private func run() async -> Bool {
    guard enabled, let connection else { return false }
    guard !uploading else { return false }
    uploading = true
    defer { uploading = false }
    do {
      let password = try EndpointKeychain.read(.webDAV, account: connection.credentialAccount)
      let client = WebDAVBackupClient(
        location: connection.location, username: connection.username, password: password,
        unmeteredNetworkOnly: true)
      let includeHistory =
        UserDefaults.standard.object(forKey: "backup.includeHistory.v1") as? Bool ?? true
      let backup = try await snapshot(includeHistory: includeHistory)
      let hashing = Task.detached(priority: .utility) {
        try SHA256.hash(data: backup.encode()).map { String(format: "%02x", $0) }.joined()
      }
      let digest = try await withTaskCancellationHandler {
        try await hashing.value
      } onCancel: { hashing.cancel() }
      try Task.checkCancellation()
      let previous = UserDefaults.standard.dictionary(forKey: Self.revisionKey) as? [String: String]
      let unchanged = previous?["digest"] == digest ? previous?["file"] : nil
      let file = try await client.upload(backup, unlessPresent: unchanged)
      try Task.checkCancellation()
      UserDefaults.standard.set(["digest": digest, "file": file], forKey: Self.revisionKey)
      record(file == unchanged ? "内容相同，已保留上一份备份。" : "自动备份已上传。")
      return true
    } catch {
      if !Task.isCancelled { record(error.localizedDescription) }
      return false
    }
  }

  private func record(_ message: String) {
    let now = Date.now
    lastMessage = message
    lastDate = now
    UserDefaults.standard.set(message, forKey: Self.messageKey)
    UserDefaults.standard.set(now, forKey: Self.dateKey)
  }

  private struct ActiveUpload: LocalizedError {
    var errorDescription: String? { "已有一份备份正在上传。" }
  }
}

@MainActor
final class WebDAVBackgroundDelegate: NSObject, UIApplicationDelegate {
  let backups = WebDAVAutomaticBackup()

  func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    ExternalLinkInbox.shared.receive(launchOptions?[.url] as? URL)
    BGTaskScheduler.shared.register(
      forTaskWithIdentifier: WebDAVAutomaticBackup.identifier, using: .main
    ) { [weak self] task in
      MainActor.assumeIsolated {
        guard let self, let task = task as? BGProcessingTask else {
          task.setTaskCompleted(success: false)
          return
        }
        self.backups.handle(task)
      }
    }
    backups.schedule()
    return true
  }

  func application(
    _ application: UIApplication, configurationForConnecting session: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    let configuration = UISceneConfiguration(name: nil, sessionRole: session.role)
    if session.role == .windowApplication {
      ExternalLinkInbox.shared.receive(options.urlContexts.first?.url)
      configuration.delegateClass = ExternalLinkSceneDelegate.self
    }
    return configuration
  }

  func application(
    _ application: UIApplication, open url: URL, options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    ExternalLinkInbox.shared.receive(url)
  }
}
