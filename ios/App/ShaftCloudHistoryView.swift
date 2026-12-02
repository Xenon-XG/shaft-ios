import CryptoKit
import Foundation
import Observation
import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class CloudHistoryStore {
  struct Settings: Codable {
    var endpoint = "https://pixshaft.com"
    var uploadsEnabled = false
  }

  private(set) var accountID: Int64?
  private(set) var settings = Settings()
  private(set) var revision = UUID()
  private(set) var contentRevision = 0
  private(set) var syncing = false
  private(set) var mutating = false
  private(set) var failure: String?
  @ObservationIgnored private var queues: [String: BrowsingHistory] = [:]
  @ObservationIgnored private var upload: Task<Void, Never>?
  @ObservationIgnored private var credentialStorage: ShaftCredentialStorage?
  private var connection: ShaftCloudHistory?

  var connected: Bool { connection != nil }
  var canRenew: Bool { connection?.canRenew == true }

  func selectAccount(_ id: Int64?) {
    guard id != accountID else { return }
    accountID = id
    resetConnection()
    settings = Settings()
    guard let id else { return }
    do {
      if let saved = UserDefaults.standard.data(forKey: Self.preferenceKey(id)) {
        settings = try JSONDecoder().decode(Settings.self, from: saved)
        try restoreConnection(owner: id)
      }
    } catch {
      failure = error.localizedDescription
    }
  }

  func connect(endpoint: String, credential: ShaftServiceCredential, owner: Int64) async throws {
    guard accountID == owner,
      let candidate = ShaftServiceSession(endpoint: endpoint, accountID: owner, credential: credential)
    else { throw ShaftCloudHistory.Failure.invalidRequest }
    let startingRevision = revision
    _ = try await ShaftCloudHistory(session: candidate).page(.init(kind: .artwork))
    try Task.checkCancellation()
    guard revision == startingRevision, accountID == owner else { throw CancellationError() }

    let address = candidate.endpoint.absoluteString
    let next = Settings(
      endpoint: address, uploadsEnabled: address == settings.endpoint && settings.uploadsEnabled)
    let encoded = try JSONEncoder().encode(next)
    let storage = ShaftCredentialStorage(key: Self.key(owner, address))
    let active = try makeConnection(endpoint: address, owner: owner, credential: credential, storage: storage)
    resetConnection()
    do { try storage.save(credential) } catch {
      try? restoreConnection(owner: owner)
      throw error
    }
    UserDefaults.standard.set(encoded, forKey: Self.preferenceKey(owner))
    settings = next
    credentialStorage = storage
    connection = active
    schedule()
  }

  private func restoreConnection(owner: Int64) throws {
    let storage = ShaftCredentialStorage(key: Self.key(owner, settings.endpoint))
    guard let credential = try storage.load() else { return }
    connection = try makeConnection(endpoint: settings.endpoint, owner: owner, credential: credential, storage: storage)
    credentialStorage = storage
    schedule()
  }

  private func makeConnection(
    endpoint: String, owner: Int64, credential: ShaftServiceCredential, storage: ShaftCredentialStorage
  ) throws -> ShaftCloudHistory {
    guard let session = ShaftServiceSession(
      endpoint: endpoint, accountID: owner, credential: credential,
      persist: { try storage.save($0) })
    else { throw ShaftCloudHistory.Failure.invalidRequest }
    return ShaftCloudHistory(session: session)
  }

  func setUploads(_ enabled: Bool, owner: Int64, scope: UUID) async throws {
    guard let connection, owner == accountID, scope == revision else { throw CancellationError() }
    guard settings.uploadsEnabled != enabled else { return }
    let next = Settings(endpoint: settings.endpoint, uploadsEnabled: enabled)
    let encoded = try JSONEncoder().encode(next)
    if !enabled {
      let pending = queue(for: connection)
      let expected = revision
      settings = next
      UserDefaults.standard.set(encoded, forKey: Self.preferenceKey(owner))
      upload?.cancel()
      _ = try await pending.clear()
      if expected == revision { failure = nil }
    } else {
      settings = next
      UserDefaults.standard.set(encoded, forKey: Self.preferenceKey(owner))
      schedule()
    }
  }

  func disconnect(owner: Int64, scope: UUID) async throws {
    guard let connection, let credentialStorage, owner == accountID, scope == revision
    else { throw CancellationError() }
    let pending = queue(for: connection)
    try credentialStorage.remove()
    UserDefaults.standard.removeObject(forKey: Self.preferenceKey(owner))
    resetConnection()
    settings = Settings()
    _ = try await pending.clear()
  }

  func enqueue(_ entry: HistoryEntry, owner: Int64, scope: UUID) async {
    guard let connection, revision == scope, connection.accountID == owner,
      settings.uploadsEnabled, !mutating
    else { return }
    let pending = queue(for: connection)
    do {
      _ = try await pending.record(entry)
      guard revision == scope else { return }
      if settings.uploadsEnabled {
        schedule()
      } else {
        try await pending.acknowledge([entry])
      }
    } catch {
      if revision == scope { failure = error.localizedDescription }
    }
  }

  func load(
    _ query: ShaftHistoryQuery, cursor: PageCursor?, owner: Int64, scope: UUID
  ) async throws -> FeedBatch<HistoryEntry> {
    guard let connection, connection.accountID == owner, revision == scope
    else { throw CancellationError() }
    let page = try await connection.page(query, cursor: cursor)
    try Task.checkCancellation()
    guard revision == scope else { throw CancellationError() }
    return page
  }

  func remove(_ entry: HistoryEntry?, owner: Int64, scope: UUID) async throws {
    guard let connection, connection.accountID == owner, revision == scope, !mutating
    else { throw CancellationError() }
    mutating = true
    defer {
      if revision == scope {
        mutating = false
        schedule()
      }
    }
    // Finish the current send before deleting so it cannot recreate an older entry.
    await upload?.value
    try Task.checkCancellation()
    guard revision == scope else { throw CancellationError() }
    let pending = queue(for: connection)
    if let entry {
      _ = try await pending.remove(id: entry.id)
      try Task.checkCancellation()
      guard revision == scope else { throw CancellationError() }
      try await connection.delete(entry)
    } else {
      _ = try await pending.clear()
      try Task.checkCancellation()
      guard revision == scope else { throw CancellationError() }
      try await connection.clear()
    }
    guard revision == scope else { throw CancellationError() }
    contentRevision &+= 1
  }

  func schedule() {
    guard let connection, settings.uploadsEnabled, !mutating, upload == nil,
      UserDefaults.standard.object(forKey: "recordBrowsingHistory.v1") as? Bool ?? true
    else { return }
    let pending = queue(for: connection)
    let scope = revision
    syncing = true
    upload = Task {
      defer {
        if revision == scope {
          syncing = false
          upload = nil
        }
      }
      do {
        try await Task.sleep(for: .seconds(2))
        while revision == scope && settings.uploadsEnabled && !mutating {
          let entries = Array(try await pending.entries().prefix(50))
          try Task.checkCancellation()
          guard revision == scope, settings.uploadsEnabled, !mutating, !entries.isEmpty,
            UserDefaults.standard.object(forKey: "recordBrowsingHistory.v1") as? Bool ?? true
          else { break }
          try await connection.report(entries)
          try await pending.acknowledge(entries)
          if revision == scope {
            failure = nil
            contentRevision &+= 1
          }
        }
      } catch {
        if revision == scope, !Task.isCancelled { failure = error.localizedDescription }
      }
    }
  }

  private func resetConnection() {
    credentialStorage?.deactivate()
    credentialStorage = nil
    if let connection { Task { await connection.close() } }
    upload?.cancel()
    upload = nil
    syncing = false
    mutating = false
    connection = nil
    failure = nil
    revision = UUID()
  }

  private func queue(for client: ShaftCloudHistory) -> BrowsingHistory {
    let key = Self.key(client.accountID, client.endpoint.absoluteString)
    if let saved = queues[key] { return saved }
    let file = URL.applicationSupportDirectory.appending(path: "PixShaft/CloudHistory/\(key).json")
    let created = BrowsingHistory(file: file)
    queues[key] = created
    return created
  }

  private static func key(_ id: Int64, _ endpoint: String) -> String {
    let digest = SHA256.hash(data: Data(endpoint.utf8))
      .map { String(format: "%02x", $0) }.joined()
    return "\(id)-\(digest)"
  }

  private static func preferenceKey(_ id: Int64) -> String { "cloudHistory.v1.\(id)" }
}

final class ShaftCredentialStorage: @unchecked Sendable {
  private let key: String
  private let service: EndpointKeychain.Service
  private let lock = NSLock()
  private var active = true

  init(key: String, service: EndpointKeychain.Service = .cloudHistory) {
    self.key = key
    self.service = service
  }

  func load() throws -> ShaftServiceCredential? {
    try lock.withLock {
      let stored = try EndpointKeychain.read(service, account: key)
      if stored.hasPrefix("{") {
        return try JSONDecoder().decode(ShaftServiceCredential.self, from: Data(stored.utf8))
      }
      return ShaftServiceCredential(accessToken: stored)
    }
  }

  func save(_ credential: ShaftServiceCredential?) throws {
    try lock.withLock {
      guard active else { throw CancellationError() }
      try write(credential)
    }
  }

  func replace(with credential: ShaftServiceCredential) throws {
    try lock.withLock {
      guard active else { throw CancellationError() }
      try write(credential)
      active = false
    }
  }

  func remove() throws {
    try lock.withLock {
      guard active else { throw CancellationError() }
      try write(nil)
      active = false
    }
  }

  func deactivate() {
    lock.withLock { active = false }
  }

  private func write(_ credential: ShaftServiceCredential?) throws {
    let encoded = try credential.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) } ?? ""
    try EndpointKeychain.write(encoded, service: service, account: key)
  }
}

struct ShaftCloudHistoryView: View {
  @Environment(SessionStore.self) private var session
  @Environment(HistoryStore.self) private var history
  @State private var kind = HistoryEntry.Kind.artwork
  @State private var input = ""
  @State private var search = ""
  @State private var settingsShown = false
  @State private var deletion: Deletion?
  @State private var failure: String?

  private struct Deletion {
    let owner: Int64
    let scope: UUID
    let entry: HistoryEntry?

    var title: String { entry == nil ? "清空此账号的云端浏览记录？" : "删除这条云端记录？" }
  }

  private var cloud: CloudHistoryStore { history.cloud }

  var body: some View {
    Group {
      if let account = session.user, cloud.accountID == account.id {
        if cloud.connected {
          historyFeed(owner: account.id)
        } else {
          ShaftStatus(
            title: "连接 Shaft 云端历史", icon: "clock.arrow.circlepath",
            message: "使用服务方为当前 Pixiv 账号签发的令牌或会话文件。"
          ) { settingsShown = true }
        }
      } else {
        ShaftSignInPrompt(title: "登录后查看云端浏览记录", icon: "person.crop.circle")
      }
    }
    .navigationTitle("云端浏览记录")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if let owner = session.user?.id, owner == cloud.accountID {
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            Button("连接设置", systemImage: "gearshape") { settingsShown = true }
            if cloud.connected {
              Button("重试上传", systemImage: "arrow.clockwise") { cloud.schedule() }
                .disabled(!cloud.settings.uploadsEnabled || cloud.syncing)
              Button("清空云端记录", role: .destructive) {
                deletion = Deletion(owner: owner, scope: cloud.revision, entry: nil)
              }
            }
          } label: {
            Label("云端历史选项", systemImage: "ellipsis.circle")
          }
          .disabled(cloud.mutating)
        }
      }
    }
    .sheet(isPresented: $settingsShown) {
      if let owner = session.user?.id {
        CloudHistoryConnectionView(cloud: cloud, owner: owner)
          .id(owner)
      }
    }
    .confirmationDialog(
      deletion?.title ?? "删除云端记录？",
      isPresented: Binding(get: { deletion != nil }, set: { if !$0 { deletion = nil } }),
      titleVisibility: .visible, presenting: deletion
    ) { request in
      Button(request.entry == nil ? "清空云端记录" : "删除", role: .destructive) { remove(request) }
    } message: { request in
      if let entry = request.entry { Text(entry.title) }
    }
    .alert("云端历史操作失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("好", role: .cancel) { failure = nil }
    } message: { Text(failure ?? "") }
    .onChange(of: session.revision) { _, _ in
      settingsShown = false
      deletion = nil
      input = ""
      search = ""
    }
  }

  private func historyFeed(owner: Int64) -> some View {
    let scope = cloud.revision
    return VStack(spacing: 8) {
      Picker("记录类别", selection: $kind) {
        Text("插画与漫画").tag(HistoryEntry.Kind.artwork)
        Text("小说").tag(HistoryEntry.Kind.novel)
        Text("画师").tag(HistoryEntry.Kind.artist)
      }
      .pickerStyle(.segmented)
      .padding(.horizontal, 20)
      if let failure = cloud.failure {
        Label(failure, systemImage: "exclamationmark.triangle")
          .font(.footnote).foregroundStyle(.secondary)
          .padding(.horizontal, 20)
      }
      PagedFeedView(
        feed: ShaftHistoryQuery(kind: kind, search: search), emptyMessage: "暂无符合条件的云端记录。",
        contentRevision: cloud.contentRevision, usesAccount: false,
        loadPage: { query, cursor, _ in try await cloud.load(query, cursor: cursor, owner: owner, scope: scope) }
      ) { entries in
        LazyVStack(alignment: .leading, spacing: 8) {
          ForEach(entries) { entry in
            NavigationLink(value: entry.link) { HistoryEntryRow(entry: entry) }
              .buttonStyle(.plain)
              .contextMenu {
                Button("删除云端记录", role: .destructive) {
                  deletion = Deletion(owner: owner, scope: scope, entry: entry)
                }
              }
          }
        }
      }
      .id(scope)
    }
    .searchable(text: $input, prompt: "搜索云端记录")
    .onSubmit(of: .search) { search = input.trimmingCharacters(in: .whitespacesAndNewlines) }
    .onChange(of: input) { _, value in if value.isEmpty { search = "" } }
  }

  private func remove(_ request: Deletion) {
    guard session.user?.id == request.owner, cloud.revision == request.scope else { return }
    Task {
      do { try await cloud.remove(request.entry, owner: request.owner, scope: request.scope) }
      catch {
        if cloud.revision == request.scope, !(error is CancellationError) { failure = error.localizedDescription }
      }
    }
  }
}

private struct CloudHistoryConnectionView: View {
  @Environment(\.dismiss) private var dismiss
  let cloud: CloudHistoryStore
  let owner: Int64
  @State private var address = ""
  @State private var token = ""
  @State private var importingSession = false
  @State private var operation: Task<Void, Never>?
  @State private var failure: String?

  var body: some View {
    NavigationStack {
      Form {
        Section("Shaft 服务") {
          TextField("HTTPS 地址", text: $address)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          SecureField("Shaft 服务访问令牌", text: $token)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          Button(cloud.connected ? "更新连接" : "连接") { connect() }
            .disabled(token.isEmpty || address.isEmpty)
          Button("导入已签发的会话 JSON") { importingSession = true }
            .disabled(address.isEmpty)
          if operation != nil { ProgressView("正在处理…") }
          if cloud.canRenew {
            Label("会话支持自动续期", systemImage: "arrow.clockwise.circle")
              .foregroundStyle(.secondary)
          }
        }
        if cloud.connected {
          Section {
            Toggle("上传此账号的新浏览记录", isOn: Binding(
              get: { cloud.settings.uploadsEnabled },
              set: { enabled in
                let scope = cloud.revision
                run { try await cloud.setUploads(enabled, owner: owner, scope: scope) }
              }))
          } footer: {
            Text("开启后，新浏览记录会发往所配置的 Shaft 服务。")
          }
          Button("断开连接", role: .destructive) {
            let scope = cloud.revision
            run {
              try await cloud.disconnect(owner: owner, scope: scope)
              dismiss()
            }
          }
        }
        if let failure { Text(failure).foregroundStyle(.secondary) }
      }
      .disabled(operation != nil)
      .navigationTitle("云端历史连接")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
      }
    }
    .onAppear { address = cloud.settings.endpoint }
    .onDisappear { operation?.cancel() }
    .fileImporter(isPresented: $importingSession, allowedContentTypes: [.json]) { result in
      switch result {
      case .success(let url): importSession(at: url)
      case .failure(let error): failure = error.localizedDescription
      }
    }
  }

  private func connect() {
    let supplied = token
    let endpoint = address
    run {
      guard let credential = ShaftServiceCredential(accessToken: supplied)
      else { throw ShaftCloudHistory.Failure.invalidRequest }
      try await cloud.connect(endpoint: endpoint, credential: credential, owner: owner)
      token = ""
      address = cloud.settings.endpoint
    }
  }

  private func importSession(at file: URL) {
    let endpoint = address
    run {
      let credential = try await ShaftServiceCredential.readSession(at: file, accountID: owner)
      try await cloud.connect(endpoint: endpoint, credential: credential, owner: owner)
      token = ""
      address = cloud.settings.endpoint
    }
  }

  private func run(_ action: @escaping @MainActor () async throws -> Void) {
    guard operation == nil else { return }
    failure = nil
    operation = Task {
      defer { operation = nil }
      do { try await action() }
      catch { if !Task.isCancelled { failure = error.localizedDescription } }
    }
  }
}

extension ShaftServiceCredential {
  static func readSession(at file: URL, accountID: Int64) async throws -> Self {
    let data = try await Task.detached(priority: .utility) {
      let access = file.startAccessingSecurityScopedResource()
      defer { if access { file.stopAccessingSecurityScopedResource() } }
      let handle = try FileHandle(forReadingFrom: file)
      defer { try? handle.close() }
      let data = try handle.read(upToCount: 32_769) ?? Data()
      guard data.count <= 32_768 else { throw ShaftServiceSession.Failure.invalidRequest }
      return data
    }.value
    try Task.checkCancellation()
    return try importSession(data, accountID: accountID)
  }
}
