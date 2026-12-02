import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

struct AccountsView: View {
  @Environment(SessionStore.self) private var session
  @State private var deleting: PixivTokens.User?

  var body: some View {
    List {
      if !session.accounts.isEmpty {
        Section("Pixiv 账号") {
          ForEach(session.accounts, id: \.id) { account in
            Button {
              session.switchAccount(to: account.id)
            } label: {
              HStack(spacing: 12) {
                Image(systemName: "person.crop.circle").foregroundStyle(ShaftTheme.accent)
                VStack(alignment: .leading, spacing: 4) {
                  Text(account.name.isEmpty ? "Pixiv 账号" : account.name).foregroundStyle(.primary)
                  Text("ID \(account.id)").font(.footnote).foregroundStyle(ShaftTheme.muted)
                }
                Spacer()
                if session.user?.id == account.id {
                  Image(systemName: "checkmark").accessibilityLabel("当前账号")
                }
              }
              .frame(minHeight: 48)
            }
            .disabled(session.signingIn || session.user?.id == account.id)
            .swipeActions(allowsFullSwipe: false) {
              Button("移除此账号", role: .destructive) { deleting = account }
                .disabled(session.signingIn)
            }
          }
        }
      }
      Section {
        if session.signingIn {
          ProgressView("正在登录…")
        } else {
          Button("通过 Pixiv 登录", systemImage: "safari") { Task { await session.signIn() } }
            .disabled(!session.canSignIn)
          Button("注册 Pixiv 账号", systemImage: "person.badge.plus") {
            Task { await session.signIn(creatingAccount: true) }
          }
          .disabled(!session.canSignIn)
          NavigationLink {
            ShaftAccountImportView()
          } label: {
            Label("从旧版 Shaft 导入账号", systemImage: "square.and.arrow.down")
          }
          .accessibilityIdentifier("accounts.import")
        }
      } header: {
        Text(session.accounts.isEmpty ? "登录方式" : "添加账号")
      } footer: {
        if !session.canSignIn {
          Text("使用 Pixiv 登录或恢复旧账号前，请先保存对应的 Pixiv 登录配置。")
        }
      }
      if session.user != nil {
        Section {
          Button("切换为访客") { session.switchAccount(to: nil) }
            .disabled(session.signingIn)
        }
      }
      Section {
        NavigationLink("Pixiv 登录配置") { PixivLoginSettingsView() }
          .accessibilityIdentifier("accounts.configuration")
          .disabled(session.signingIn)
      }
      if let error = session.errorMessage {
        Text(error).font(.subheadline).foregroundStyle(.secondary)
      }
    }
    .scrollContentBackground(.hidden)
    .background(ShaftTheme.background)
    .navigationTitle(session.accounts.isEmpty ? "登录或导入" : "账号管理")
    .confirmationDialog(
      "移除此账号？",
      isPresented: Binding(
        get: { deleting != nil }, set: { if !$0 { deleting = nil } }
      ), titleVisibility: .visible, presenting: deleting
    ) { account in
      Button("移除", role: .destructive) {
        session.removeAccount(account.id)
        deleting = nil
      }
    } message: { account in
      let name = account.name.isEmpty ? "Pixiv ID \(account.id)" : account.name
      Text("移除 \(name) 会清除此账号尚未同步的收藏和关注。")
    }
  }
}

private struct ShaftAccountImportView: View {
  @Environment(SessionStore.self) private var session
  @Environment(\.dismiss) private var dismiss
  @State private var choosingFile = false
  @State private var fileToRead: URL?
  @State private var token = ""
  @State private var accounts: [ShaftAccountImport.Account] = []
  @State private var failure: String?

  var body: some View {
    Form {
      Section {
        Button("从文件选择", systemImage: "folder") { choosingFile = true }
          .accessibilityIdentifier("accountImport.file")
        PasteButton(payloadType: String.self) { values in
          if let value = values.first { load { try ShaftAccountImport.read(Data(value.utf8)) } }
        }
        SecureField("刷新令牌", text: $token)
          .textInputAutocapitalization(.never).autocorrectionDisabled()
        Button("载入刷新令牌", systemImage: "key") {
          load { try ShaftAccountImport.read(Data(token.utf8)) }
          token = ""
        }
        .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        if fileToRead != nil { ProgressView("正在读取账号备份…") }
      } header: {
        Text("旧版 Shaft 账号")
      } footer: {
        Text("选择 Shaft-Backup.json、单个账号 JSON，或粘贴刷新令牌。点选下方账号后，应用会向 Pixiv 验证并保存已验证的会话。")
      }
      if !accounts.isEmpty {
        Section("选择要恢复的账号") {
          ForEach(accounts) { account in
            Button {
              Task {
                if await session.signIn(with: account) { dismiss() }
              }
            } label: {
              Label {
                VStack(alignment: .leading, spacing: 4) {
                  Text(account.user.flatMap { $0.name.isEmpty ? nil : $0.name } ?? "Pixiv 账号")
                  if let user = account.user { Text("ID \(user.id)").font(.caption).foregroundStyle(.secondary) }
                }
              } icon: { Image(systemName: "person.crop.circle") }
            }
            .disabled(!session.canSignIn)
          }
        }
      }
      if !session.canSignIn {
        NavigationLink("Pixiv 登录配置") { PixivLoginSettingsView() }
      }
      if session.signingIn { ProgressView("正在验证 Pixiv 账号…") }
      if let message = failure ?? session.errorMessage {
        Text(message).font(.footnote).foregroundStyle(.secondary)
      }
    }
    .disabled(session.signingIn || fileToRead != nil)
    .navigationTitle("导入旧账号")
    .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.data]) { result in
      switch result {
      case .success(let url): fileToRead = url
      case .failure(let error):
        if (error as? CocoaError)?.code == .userCancelled { return }
        failure = "无法打开所选账号备份。"
      }
    }
    .task(id: fileToRead) {
      guard let url = fileToRead else { return }
      defer { fileToRead = nil }
      let reader = Task.detached(priority: .userInitiated) {
        try readSelectedDocument(url, using: ShaftAccountImport.read(from:))
      }
      do {
        let imported = try await withTaskCancellationHandler {
          try await reader.value
        } onCancel: { reader.cancel() }
        try Task.checkCancellation()
        load { imported }
      } catch {
        if !Task.isCancelled { showImportError(error) }
      }
    }
  }

  private func load(_ operation: () throws -> [ShaftAccountImport.Account]) {
    do {
      accounts = try operation()
      failure = nil
    } catch {
      showImportError(error)
    }
  }

  private func showImportError(_ error: any Error) {
    failure = (error as? ShaftAccountImportError)?.errorDescription ?? "无法读取这份旧版 Shaft 账号备份。"
  }
}

struct PixivLoginSettingsView: View {
  @Environment(SessionStore.self) private var session
  @State private var clientID = ""
  @State private var secret = ""
  @State private var salt = ""
  @State private var feedback: String?
  @State private var confirmingRemoval = false
  @State private var choosingFile = false
  @State private var selectedFile: URL?

  private var draft: PixivLoginProfile? {
    PixivLoginProfile(clientID: clientID, clientSecret: secret, hashSalt: salt)
  }

  var body: some View {
    Form {
      Section {
        LabeledContent("当前方式", value: session.loginSource.rawValue)
        if session.canSignIn {
          Button(session.user == nil ? "登录 Pixiv" : "添加 Pixiv 账号") {
            Task { await session.signIn() }
          }
        }
        if session.signingIn { ProgressView("正在登录…") }
        if let error = session.errorMessage {
          Text(error).font(.footnote).foregroundStyle(.secondary)
        }
      }
      Section {
        Button("从文件导入", systemImage: "folder") { choosingFile = true }
          .accessibilityIdentifier("loginConfig.import")
        if selectedFile != nil { ProgressView("正在读取配置…") }
        TextField("客户端 ID", text: $clientID)
          .accessibilityIdentifier("loginConfig.clientID")
        SecureField("客户端密钥", text: $secret)
          .accessibilityIdentifier("loginConfig.secret")
        SecureField("客户端哈希盐", text: $salt)
          .accessibilityIdentifier("loginConfig.salt")
        Button("保存本机配置") {
          if let draft { save(draft) }
        }
        .disabled(draft == nil)
        .accessibilityIdentifier("loginConfig.save")
        if session.loginSource == .device {
          Button("移除本机配置", role: .destructive) { confirmingRemoval = true }
        }
      } header: {
        Text("本机客户端配置")
      } footer: {
        Text("可从 JSON 或 .xcconfig 文件填入这三项，也可手动填写。点「保存本机配置」后写入本机钥匙串，已登录账号按客户端 ID 保存。")
      }
      .textInputAutocapitalization(.never)
      .autocorrectionDisabled()
    }
    .disabled(session.signingIn || selectedFile != nil)
    .navigationTitle("Pixiv 登录配置")
    .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.data]) { result in
      switch result {
      case .success(let url):
        selectedFile = url
      case .failure(let error):
        if (error as? CocoaError)?.code == .userCancelled { return }
        feedback = "无法打开所选文件。请在「文件」中确认它已下载后重试。"
      }
    }
    .task(id: selectedFile) {
      guard let url = selectedFile else { return }
      defer { selectedFile = nil }
      do {
        let data = try await Task.detached(priority: .userInitiated) {
          try readLoginFile(url)
        }.value
        try Task.checkCancellation()
        let profile = try PixivLoginProfile.importing(data)
        clientID = profile.clientID
        secret = profile.clientSecret
        salt = profile.hashSalt
      } catch {
        guard !Task.isCancelled else { return }
        feedback = (error as? PixivLoginProfileImportError)?.errorDescription
          ?? "无法读取所选文件。请在「文件」中确认它已下载后重试。"
      }
    }
    .confirmationDialog("移除本机登录配置？", isPresented: $confirmingRemoval, titleVisibility: .visible) {
      Button("移除", role: .destructive) { save(nil) }
    } message: {
      Text("应用会恢复构建内的配置或进入访客模式。原账号资料仍保存在对应客户端 ID 下。")
    }
    .alert(
      "Pixiv 登录配置",
      isPresented: Binding(get: { feedback != nil }, set: { if !$0 { feedback = nil } })
    ) {
      Button("好", role: .cancel) { feedback = nil }
    } message: { Text(feedback ?? "") }
  }

  private func save(_ profile: PixivLoginProfile?) {
    do {
      try session.setDeviceLoginProfile(profile)
      clientID = ""
      secret = ""
      salt = ""
      feedback = profile == nil ? "已移除本机配置。" : "本机登录配置已保存。"
    } catch {
      feedback = error.localizedDescription
    }
  }
}

func readSelectedDocument<Value>(_ url: URL, using read: (URL) throws -> Value) throws -> Value {
  let scoped = url.startAccessingSecurityScopedResource()
  defer { if scoped { url.stopAccessingSecurityScopedResource() } }
  var failure: NSError?
  var result: Result<Value, Error>?
  NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &failure) { file in
    result = Result { try read(file) }
  }
  if let failure { throw failure }
  guard let result else { throw CocoaError(.fileReadUnknown) }
  return try result.get()
}

private func readLoginFile(_ url: URL) throws -> Data {
  try readSelectedDocument(url) { file in
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }
    let limit = PixivLoginProfile.maximumImportBytes + 1
    var bytes = Data()
    while bytes.count < limit, let chunk = try handle.read(upToCount: limit - bytes.count), !chunk.isEmpty {
      bytes.append(chunk)
    }
    return bytes
  }
}
