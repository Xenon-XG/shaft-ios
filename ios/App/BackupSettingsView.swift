import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

struct BackupSettingsView: View {
  @Environment(WebDAVAutomaticBackup.self) private var backups
  @AppStorage("backup.includeHistory.v1") private var includeHistory = true
  @State private var endpoint = SavedWebDAVConnection.stored()?.location.root.absoluteString ?? ""
  @State private var folder = SavedWebDAVConnection.stored()?.location.folder ?? "Shaft"
  @State private var username = SavedWebDAVConnection.stored()?.username ?? ""
  @State private var password = ""
  @State private var files: [WebDAVBackupFile]?
  @State private var activity: Task<Void, Never>?
  @State private var feedback: String?
  @State private var exporting = false
  @State private var exportFile: BinaryExportFile?
  @State private var pendingRestore: ShaftBackup?

  private var connection: SavedWebDAVConnection? {
    SavedWebDAVConnection(endpoint: endpoint, folder: folder, username: username)
  }

  private var credentialAccount: String? {
    SavedWebDAVConnection(endpoint: endpoint, folder: "Shaft", username: username)?.credentialAccount
  }

  private var client: WebDAVBackupClient? {
    guard let connection, !connection.username.isEmpty || password.isEmpty else { return nil }
    return WebDAVBackupClient(
      location: connection.location, username: connection.username, password: password)
  }

  var body: some View {
    @Bindable var backups = backups
    Form {
      Section {
        Toggle("包含浏览记录", isOn: $includeHistory)
        Button("导出 JSON 备份") { export() }
        MigrationLink()
      } header: {
        Text("本地备份")
      } footer: {
      Text("备份包含外观、屏蔽、置顶画师和搜索记录。浏览记录可选。本地文件可在「导入与迁移」恢复。")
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
        Button("上传当前备份") { upload() }.disabled(client == nil || backups.uploading)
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
      Section {
        Toggle("自动备份", isOn: $backups.enabled)
          .disabled(backups.connection == nil && !backups.enabled)
        if let status = backups.schedulingError {
          Text(status).font(.footnote).foregroundStyle(.secondary)
        }
        if let message = backups.lastMessage, let date = backups.lastDate {
          LabeledContent("上次自动备份") {
            VStack(alignment: .trailing, spacing: 4) {
              Text(date.formatted(date: .abbreviated, time: .shortened))
              Text(message).font(.caption)
            }
          }
        }
      } footer: {
        Text("自动备份使用已保存的连接。iOS 决定实际运行时间，仅使用非计量网络。")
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
    .onChange(of: connection?.location) { _, _ in files = nil }
    .onDisappear { activity?.cancel() }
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
      Button("合并") {
        run {
          try await backups.restore(backup)
          feedback = "备份已合并。"
        }
      }
      Button("取消", role: .cancel) {}
    } message: { backup in
      Text(
        backup.preferences == nil
          ? "备份中的记录将与本机记录合并。"
          : "备份中的记录将与本机记录合并，同时应用其中可在 iOS 使用的设置。")
    }
    .alert(
      "备份与恢复",
      isPresented: Binding(get: { feedback != nil }, set: { if !$0 { feedback = nil } })
    ) {
      Button("好", role: .cancel) { feedback = nil }
    } message: { Text(feedback ?? "") }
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
      let backup = try await backups.snapshot(includeHistory: includeHistory)
      let data = try await Task.detached(priority: .utility) { try backup.encode() }.value
      try Task.checkCancellation()
      exportFile = BinaryExportFile(data: data)
      exporting = true
    }
  }

  private func saveConnection() {
    guard client != nil, let connection else { return }
    do {
      try backups.saveConnection(connection, password: password)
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
      try await backups.uploadManually(with: client, includeHistory: includeHistory)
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
