import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

struct BackupSettingsView: View {
  @Environment(AppPreferences.self) private var preferences
  @Environment(HistoryStore.self) private var history
  @Environment(PinnedArtistStore.self) private var artists
  @Environment(SearchLibrary.self) private var searches
  @AppStorage("recordBrowsingHistory.v1") private var recordHistory = true
  @AppStorage("backup.includeHistory.v1") private var includeHistory = true
  @State private var endpoint = UserDefaults.standard.string(forKey: Keys.endpoint) ?? ""
  @State private var folder = UserDefaults.standard.string(forKey: Keys.folder) ?? "Shaft"
  @State private var username = UserDefaults.standard.string(forKey: Keys.username) ?? ""
  @State private var password = ""
  @State private var files: [WebDAVBackupFile]?
  @State private var activity: Task<Void, Never>?
  @State private var feedback: String?
  @State private var importing = false
  @State private var exporting = false
  @State private var exportFile: BinaryExportFile?
  @State private var pendingRestore: ShaftBackup?

  private enum Keys {
    static let endpoint = "webDAV.endpoint.v1"
    static let folder = "webDAV.folder.v1"
    static let username = "webDAV.username.v1"
  }

  private var location: WebDAVLocation? { WebDAVLocation(endpoint: endpoint, folder: folder) }
  private var accountName: String { username.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var credentialAccount: String? {
    WebDAVLocation(endpoint: endpoint, folder: "Shaft")
      .map { $0.root.absoluteString + "\n" + accountName }
  }

  private var client: WebDAVBackupClient? {
    guard let location, !accountName.contains(":"),
      accountName.rangeOfCharacter(from: .controlCharacters) == nil,
      !accountName.isEmpty || password.isEmpty
    else { return nil }
    return WebDAVBackupClient(location: location, username: accountName, password: password)
  }

  var body: some View {
    Form {
      Section {
        Toggle("包含浏览记录", isOn: $includeHistory)
        Button("导出 JSON 备份") { export() }
        Button("导入 Shaft 备份") { importing = true }
      } header: {
        Text("本地备份")
      } footer: {
        Text("备份包含外观、屏蔽、置顶画师和搜索记录。浏览记录可选。")
      }
      Section("WebDAV 连接") {
        TextField("HTTPS 地址", text: $endpoint)
          .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
        TextField("备份目录", text: $folder)
          .textInputAutocapitalization(.never).autocorrectionDisabled()
        TextField("用户名", text: $username)
          .textInputAutocapitalization(.never).autocorrectionDisabled()
        SecureField("应用密码", text: $password)
        Button("保存连接") { saveConnection() }.disabled(client == nil)
        Button("测试连接") { checkConnection() }.disabled(client == nil)
      }
      Section {
        Button("上传当前备份") { upload() }.disabled(client == nil)
        Button("刷新备份列表") { refresh() }.disabled(client == nil)
        if let files, files.isEmpty { Text("目录中没有 Shaft 备份。").foregroundStyle(.secondary) }
        ForEach(files ?? []) { file in
          Button {
            download(file)
          } label: {
            VStack(alignment: .leading, spacing: 4) {
              Text(file.date.formatted(date: .abbreviated, time: .shortened))
              Text(file.name).font(.caption).foregroundStyle(.secondary)
            }
          }
        }
      } header: {
        Text("WebDAV 备份")
      } footer: {
        Text("备份写到你指定的服务器。Pixiv 登录凭据和 WebDAV 应用密码保存在设备钥匙串。")
      }
    }
    .disabled(activity != nil)
    .navigationTitle("备份与恢复")
    .safeAreaInset(edge: .bottom) {
      if activity != nil {
        HStack(spacing: 18) {
          ProgressView("处理备份…")
          Button("取消") { activity?.cancel() }
        }
        .frame(maxWidth: .infinity).padding(12).background(.regularMaterial)
      }
    }
    .onChange(of: credentialAccount, initial: true) { _, account in
      password = ""
      if let account {
        do { password = try EndpointKeychain.read(.webDAV, account: account) } catch {
          feedback = error.localizedDescription
        }
      }
      files = nil
    }
    .onChange(of: location) { _, _ in files = nil }
    .onDisappear { activity?.cancel() }
    .fileImporter(
      isPresented: $importing, allowedContentTypes: [.json, UTType(filenameExtension: "gz") ?? .data]
    ) { result in
      switch result {
      case .success(let url): importBackup(at: url)
      case .failure(let error): feedback = error.localizedDescription
      }
    }
    .fileExporter(
      isPresented: $exporting, document: exportFile, contentType: .json,
      defaultFilename: "PixShaft-Backup"
    ) { result in
      if case .failure(let error) = result { feedback = error.localizedDescription }
      exportFile = nil
    }
    .confirmationDialog(
      "合并这份备份？",
      isPresented: Binding(
        get: { pendingRestore != nil }, set: { if !$0 { pendingRestore = nil } }),
      titleVisibility: .visible, presenting: pendingRestore
    ) { backup in
      Button("合并") { run { try await apply(backup) } }
      Button("取消", role: .cancel) {}
    } message: { backup in
      Text(
        backup.preferences == nil
          ? "备份中的记录将与本机记录合并。"
          : "备份中的记录将与本机记录合并，同时应用备份中的外观和浏览记录设置。")
    }
    .alert(
      "备份与恢复",
      isPresented: Binding(get: { feedback != nil }, set: { if !$0 { feedback = nil } })
    ) {
      Button("好", role: .cancel) { feedback = nil }
    } message: { Text(feedback ?? "") }
  }

  private func snapshot() async throws -> ShaftBackup {
    ShaftBackup(
      preferences: .init(
        appearance: preferences.appearance.rawValue, accent: preferences.accent.rawValue,
        tabletTwoPane: preferences.tabletTwoPane, recordHistory: recordHistory),
      contentFilter: preferences.filter, pinnedArtists: artists.artists, searches: searches.snapshot(),
      history: includeHistory ? try await history.snapshot() : nil)
  }

  private func apply(_ backup: ShaftBackup) async throws {
    if let records = backup.history { try await history.merge(records) }
    if let pinned = backup.pinnedArtists { try artists.merge(pinned) }
    if let keywords = backup.searches { searches.merge(keywords) }
    if let filter = backup.contentFilter {
      preferences.filter.mergeBlocklist(filter)
      if backup.preferences != nil { preferences.filter.aiVisibility = filter.aiVisibility }
    }
    if let settings = backup.preferences {
      if let appearance = AppAppearance(rawValue: settings.appearance) {
        preferences.appearance = appearance
      }
      if let accent = AppAccent(rawValue: settings.accent) { preferences.accent = accent }
      preferences.tabletTwoPane = settings.tabletTwoPane
      recordHistory = settings.recordHistory
    }
    feedback = "备份已合并。"
  }

  private func run(_ work: @escaping @MainActor () async throws -> Void) {
    guard activity == nil else { return }
    feedback = nil
    activity = Task {
      defer { activity = nil }
      do { try await work() } catch {
        if !Task.isCancelled { feedback = error.localizedDescription }
      }
    }
  }

  private func export() {
    run {
      let backup = try await snapshot()
      let data = try await Task.detached(priority: .utility) { try backup.encode() }.value
      try Task.checkCancellation()
      exportFile = BinaryExportFile(data: data)
      exporting = true
    }
  }

  private func importBackup(at url: URL) {
    run {
      let backup = try await Task.detached(priority: .utility) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try ShaftBackup.read(Data(contentsOf: url, options: .mappedIfSafe))
      }.value
      try Task.checkCancellation()
      pendingRestore = backup
    }
  }

  private func saveConnection() {
    guard let client, let credentialAccount else { return }
    do {
      try EndpointKeychain.write(password, service: .webDAV, account: credentialAccount)
      UserDefaults.standard.set(client.location.root.absoluteString, forKey: Keys.endpoint)
      UserDefaults.standard.set(client.location.folder, forKey: Keys.folder)
      UserDefaults.standard.set(accountName, forKey: Keys.username)
      feedback = "WebDAV 连接设置已保存。"
    } catch {
      feedback = error.localizedDescription
    }
  }

  private func checkConnection() {
    guard let client else { return }
    run {
      try await client.checkConnection()
      try Task.checkCancellation()
      feedback = "WebDAV 连接正常。"
    }
  }

  private func upload() {
    guard let client else { return }
    run {
      let backup = try await snapshot()
      _ = try await client.upload(backup)
      feedback = "备份已上传。"
    }
  }

  private func refresh() {
    guard let client else { return }
    run {
      let remote = try await client.backups()
      try Task.checkCancellation()
      files = remote
    }
  }

  private func download(_ file: WebDAVBackupFile) {
    guard let client else { return }
    run {
      let backup = try await client.download(file)
      try Task.checkCancellation()
      pendingRestore = backup
    }
  }
}
