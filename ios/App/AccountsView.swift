import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

struct AccountsView: View {
  @Environment(SessionStore.self) private var session
  @State private var deleting: PixivTokens.User?

  var body: some View {
    List {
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
        if session.canSignIn {
          Button {
            Task { await session.signIn() }
          } label: {
            if session.signingIn {
              ProgressView("正在登录…")
            } else {
              Label("添加账号", systemImage: "person.badge.plus")
            }
          }
          .disabled(session.signingIn)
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
          .disabled(session.signingIn)
      }
      if let error = session.errorMessage {
        Text(error).font(.subheadline).foregroundStyle(.secondary)
      }
    }
    .scrollContentBackground(.hidden)
    .background(ShaftTheme.background)
    .navigationTitle("账号管理")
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

private func readLoginFile(_ url: URL) throws -> Data {
  let scoped = url.startAccessingSecurityScopedResource()
  defer { if scoped { url.stopAccessingSecurityScopedResource() } }
  var failure: NSError?
  var result: Result<Data, Error>?
  NSFileCoordinator(filePresenter: nil).coordinate(readingItemAt: url, options: [], error: &failure) { file in
    result = Result {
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
  if let failure { throw failure }
  guard let result else { throw CocoaError(.fileReadUnknown) }
  return try result.get()
}
