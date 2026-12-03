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
        }
      } header: {
        Text(session.accounts.isEmpty ? "登录方式" : "添加账号")
      } footer: {
        if !session.canSignIn {
          Text("网页登录和注册需要先保存 Pixiv 登录配置。")
        }
        Text("旧账号和备份可在「我的 → 导入与迁移」恢复。")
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
    .navigationTitle(session.accounts.isEmpty ? "登录 Pixiv" : "账号管理")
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

struct MigrationLink: View {
  var body: some View {
    NavigationLink {
      ShaftMigrationView()
    } label: {
      BrowseRow(title: "导入与迁移", symbol: "square.and.arrow.down",
                detail: "Shaft 备份、旧账号和登录配置")
        .padding(.horizontal, 12)
        .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 14))
    }
    .accessibilityIdentifier("migration.open")
  }
}

private struct ShaftMigrationView: View {
  private enum Prompt {
    case restore
    case configuration

    var title: String {
      switch self {
      case .restore: "确认恢复？"
      case .configuration: "添加 Pixiv 登录配置"
      }
    }
  }

  @Environment(SessionStore.self) private var session
  @Environment(WebDAVAutomaticBackup.self) private var backups
  @State private var choosingFile = false
  @State private var choosingLoginFile = false
  @State private var prompt: Prompt?
  @State private var showingManualLogin = false
  @State private var selectedFile: URL?
  @State private var backup: ShaftBackup?
  @State private var accounts: [ShaftAccountImport.Account] = []
  @State private var profile: PixivLoginProfile?
  @State private var filename: String?
  @State private var token = ""
  @State private var message: String?
  @State private var restoring = false
  @State private var appliedBackup = false
  @State private var savedConfiguration = false
  @State private var restoredAccounts: Set<UUID> = []
  @State private var accountFailures: [UUID: String] = [:]

  private var pendingAccounts: [ShaftAccountImport.Account] {
    accounts.filter { !restoredAccounts.contains($0.id) }
  }

  private var pendingBackup: Bool { backup != nil && !appliedBackup }
  private var pendingProfile: Bool { profile != nil && !savedConfiguration }
  private var hasPreview: Bool { backup != nil || profile != nil || !accounts.isEmpty }
  private var hasLoginConfiguration: Bool { session.canSignIn || pendingProfile }

  private var canRestore: Bool {
    pendingBackup || pendingProfile || (session.canSignIn && !pendingAccounts.isEmpty)
  }

  private var restoreTitle: String {
    if backup == nil && accounts.isEmpty { return "保存登录配置" }
    if pendingProfile && !pendingBackup && !pendingAccounts.isEmpty { return "保存配置并恢复账号" }
    if appliedBackup || savedConfiguration || !restoredAccounts.isEmpty { return "继续恢复" }
    return "恢复全部"
  }

  var body: some View {
    Form {
      Section {
        Button("选择文件", systemImage: "folder") { selectFile() }
          .accessibilityIdentifier("migration.choose")
        if selectedFile != nil { ProgressView("正在读取文件…") }
        if let filename { LabeledContent("最近选择", value: filename) }
      } footer: {
        Text("支持 Shaft 备份、账号 JSON 和 Pixiv 登录配置。选好文件后，可以先核对内容，再一起恢复。")
      }

      if let backup { backupSection(backup) }
      if let profile { loginConfiguration(profile) }
      if !accounts.isEmpty { accountSection(accounts) }
      Section {
        DisclosureGroup("粘贴账号 JSON 或刷新令牌") {
          PasteButton(payloadType: String.self) { values in
            if let value = values.first { previewClipboard(value) }
          }
          SecureField("刷新令牌", text: $token)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
          Button("读取令牌", systemImage: "key") {
            previewClipboard(token)
            token = ""
          }
          .disabled(token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
      }
    }
    .disabled(selectedFile != nil || restoring || session.signingIn)
    .safeAreaInset(edge: .bottom) {
      if hasPreview { restoreBar }
    }
    .navigationTitle("导入与迁移")
    .fileImporter(isPresented: $choosingFile, allowedContentTypes: [.data]) { result in
      switch result {
      case .success(let url):
        selectedFile = url
      case .failure(let error):
        if (error as? CocoaError)?.code != .userCancelled { message = "无法打开所选文件。" }
      }
    }
    .task(id: selectedFile) {
      guard let file = selectedFile else { return }
      defer { selectedFile = nil }
      let reader = Task.detached(priority: .userInitiated) {
        try readSelectedDocument(file, using: ShaftMigrationFile.read(from:))
      }
      do {
        let result = try await withTaskCancellationHandler {
          try await reader.value
        } onCancel: { reader.cancel() }
        try Task.checkCancellation()
        guard !choosingLoginFile || result.loginProfile != nil else {
          message = "请选择包含 Pixiv OAuth 客户端 ID、密钥和哈希盐的配置文件。"
          return
        }
        show(result, name: file.lastPathComponent, configurationOnly: choosingLoginFile)
      } catch {
        if !Task.isCancelled { report(error) }
      }
    }
    .confirmationDialog(
      prompt?.title ?? "", isPresented: Binding(
        get: { prompt != nil }, set: { if !$0 { prompt = nil } }
      ), titleVisibility: .visible, presenting: prompt
    ) { action in
      switch action {
      case .restore:
        Button("确认恢复", action: startRestore)
      case .configuration:
        Button("选择配置文件") { selectFile(forLogin: true) }
        Button("手动填写配置") { showingManualLogin = true }
      }
      Button("取消", role: .cancel) {}
    } message: { action in
      switch action {
      case .restore:
        if pendingAccounts.isEmpty {
          Text("将恢复此页列出的内容。")
        } else if hasLoginConfiguration {
          Text("将恢复本页内容，并向 Pixiv 验证待恢复的账号。")
        } else {
          Text("先恢复本机数据。添加对应的 Pixiv 登录配置后，可以继续恢复 \(pendingAccounts.count) 个账号。")
        }
      case .configuration:
        Text("请选择或填写旧账号对应的 Pixiv OAuth 客户端配置，然后即可继续恢复 \(pendingAccounts.count) 个账号。")
      }
    }
    .sheet(isPresented: $showingManualLogin) {
      NavigationStack {
        PixivLoginSettingsView(
          restoresAccountsOnSave: !pendingBackup,
          onMigrationSave: {
            showingManualLogin = false
            if !pendingBackup { startRestore() }
          }
        )
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("取消") { showingManualLogin = false }
              .accessibilityIdentifier("migration.cancelConfiguration")
          }
        }
      }
    }
    .alert("导入与迁移", isPresented: Binding(
      get: { message != nil }, set: { if !$0 { message = nil } }
    )) {
      Button("好", role: .cancel) { message = nil }
    } message: { Text(message ?? "") }
  }

  private var restoreBar: some View {
    Group {
      if restoring {
        ProgressView("正在恢复…")
      } else if canRestore {
        Button(restoreTitle, systemImage: "arrow.down.to.line") { prompt = .restore }
          .buttonStyle(ShaftPrimaryButton())
          .disabled(selectedFile != nil || session.signingIn)
          .accessibilityIdentifier("migration.restore")
      } else if pendingAccounts.isEmpty {
        Label("恢复完成", systemImage: "checkmark.circle.fill")
      } else {
        VStack(spacing: 5) {
          Button("添加 Pixiv 登录配置", systemImage: "key") { prompt = .configuration }
            .buttonStyle(ShaftPrimaryButton())
            .disabled(selectedFile != nil || session.signingIn)
            .accessibilityIdentifier("migration.configure")
          Text("\(pendingAccounts.count) 个账号待恢复").font(.footnote).foregroundStyle(.secondary)
        }
      }
    }
    .frame(maxWidth: .infinity, minHeight: 44)
    .padding(.horizontal, 20).padding(.vertical, 8)
    .background(.regularMaterial)
  }

  private func backupSection(_ backup: ShaftBackup) -> some View {
    Section("本机数据") {
      if backup.preferences != nil { Label("外观与浏览设置", systemImage: "gearshape") }
      if let filter = backup.contentFilter {
        let count = filter.tags.count + filter.artists.count + filter.artworks.count + filter.novels.count
        if count > 0 { LabeledContent("屏蔽项", value: "\(count)") }
      }
      if let history = backup.history, !history.isEmpty { LabeledContent("浏览记录", value: "\(history.count)") }
      if let searches = backup.searches, !searches.isEmpty {
        LabeledContent("搜索记录", value: "\(searches.values.reduce(0) { $0 + $1.count })")
      }
      if let pinned = backup.pinnedArtists, !pinned.isEmpty { LabeledContent("置顶画师", value: "\(pinned.count)") }
      if let saved = backup.savedCollections, !saved.isEmpty { LabeledContent("Shaft 精华", value: "\(saved.count)") }
      if appliedBackup {
        Label("本机数据已恢复", systemImage: "checkmark.circle")
      }
    }
  }

  private func loginConfiguration(_ profile: PixivLoginProfile) -> some View {
    Section {
      LabeledContent("客户端 ID", value: profile.clientID)
        .accessibilityIdentifier("migration.clientID")
      if savedConfiguration {
        Label("登录配置已保存", systemImage: "checkmark.circle")
      }
    } header: {
      Text("Pixiv 登录配置")
    } footer: {
      Text("保存后会使用此客户端及对应账号。密钥和哈希盐写入设备钥匙串。")
    }
  }

  private func accountSection(_ accounts: [ShaftAccountImport.Account]) -> some View {
    Section {
      ForEach(accounts) { account in
        if restoredAccounts.contains(account.id) {
          accountRow(account, restored: true)
        } else {
          Button {
            prompt = hasLoginConfiguration ? .restore : .configuration
          } label: {
            accountRow(account, restored: false)
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("migration.account.\(account.user.map { String($0.id) } ?? account.id.uuidString)")
          .accessibilityHint(hasLoginConfiguration ? "打开批量恢复确认" : "添加 Pixiv 登录配置")
        }
      }
      if session.signingIn { ProgressView("正在验证 Pixiv 账号…") }
      if !accountFailures.isEmpty, session.canSignIn {
        Button("通过 Pixiv 网页重新登录", systemImage: "safari") {
          Task { await reauthorizeAccount() }
        }
      }
      if !accountFailures.isEmpty {
        NavigationLink("手动填写登录配置") { PixivLoginSettingsView() }
      }
    } header: {
      Text("Pixiv 账号")
    } footer: {
      Text(hasLoginConfiguration
           ? "点按待恢复的账号可以确认批量恢复。"
           : "点按待配置的账号可添加登录配置，也可以先恢复本机数据。")
    }
  }

  private func accountRow(_ account: ShaftAccountImport.Account, restored: Bool) -> some View {
    let name = account.user.flatMap { $0.name.isEmpty ? nil : $0.name } ?? "Pixiv 账号"
    let status = restored ? "已恢复" : hasLoginConfiguration ? "待恢复" : "待配置"
    let detail = account.user.map { "ID \($0.id) · \(status)" } ?? status
    return HStack(spacing: 12) {
      Image(systemName: restored ? "checkmark.circle" : "person.crop.circle")
        .font(.title3).foregroundStyle(.tint).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(name)
        Text(accountFailures[account.id] ?? detail)
          .font(.footnote).foregroundStyle(.secondary)
      }
      Spacer(minLength: 8)
      if !restored {
        Image(systemName: "chevron.right").font(.caption.weight(.semibold))
          .foregroundStyle(.secondary).accessibilityHidden(true)
      }
    }
    .frame(minHeight: 44)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }

  private func selectFile(forLogin: Bool = false) {
    choosingLoginFile = forLogin
    choosingFile = true
  }

  private func previewClipboard(_ value: String) {
    do {
      show(try ShaftMigrationFile.read(Data(value.utf8), allowingToken: true), name: nil)
    } catch {
      report(error)
    }
  }

  private func show(_ result: ShaftMigrationFile, name: String?, configurationOnly: Bool = false) {
    filename = name
    if let incoming = result.loginProfile {
      profile = incoming
      savedConfiguration = false
    }
    if !configurationOnly && (result.backup != nil || !result.accounts.isEmpty) {
      backup = result.backup
      accounts = result.accounts
      restoredAccounts = []
      accountFailures = [:]
      appliedBackup = false
    }
  }

  @MainActor
  private func reauthorizeAccount() async {
    let previous = session.revision
    await session.signIn()
    if let error = session.errorMessage {
      message = error
    } else if session.revision != previous, let user = session.user {
      for account in pendingAccounts where account.user?.id == user.id {
        restoredAccounts.insert(account.id)
        accountFailures[account.id] = nil
      }
    }
  }

  @MainActor
  private func startRestore() {
    guard !restoring else { return }
    restoring = true
    Task { await restoreAll() }
  }

  @MainActor
  private func restoreAll() async {
    defer { restoring = false }
    if let backup, pendingBackup {
      do {
        try await backups.restore(backup)
        appliedBackup = true
      } catch {
        message = "无法完成本机数据恢复。可以再次尝试。"
      }
    }
    if let profile, pendingProfile {
      do {
        try session.setDeviceLoginProfile(profile)
        savedConfiguration = true
      } catch {
        message = error.localizedDescription
        return
      }
    }
    guard session.canSignIn else { return }
    // The Android export lists the most recently used account first.
    for account in pendingAccounts {
      if await session.restoreAccount(account) {
        restoredAccounts.insert(account.id)
        accountFailures[account.id] = nil
      } else {
        accountFailures[account.id] = session.errorMessage ?? "暂时无法验证此账号。"
      }
    }
  }

  private func report(_ error: any Error) {
    if let error = error as? ShaftBackupError, error != .invalidBackup {
      message = error.errorDescription
    } else if let error = error as? ShaftAccountImportError {
      message = error.errorDescription
    } else if error is CocoaError {
      message = "无法读取所选文件。请在「文件」中确认它已下载后重试。"
    } else {
      message = "无法识别文件内容。请选择 Shaft 备份、含刷新令牌的账号 JSON 或 Pixiv 登录配置。"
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
  private let restoresAccountsOnSave: Bool
  private let onMigrationSave: (@MainActor () -> Void)?

  init(restoresAccountsOnSave: Bool = false, onMigrationSave: (@MainActor () -> Void)? = nil) {
    self.restoresAccountsOnSave = restoresAccountsOnSave
    self.onMigrationSave = onMigrationSave
  }

  private var draft: PixivLoginProfile? {
    PixivLoginProfile(clientID: clientID, clientSecret: secret, hashSalt: salt)
  }

  var body: some View {
    Form {
      if onMigrationSave == nil {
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
      }
      Section {
        TextField("客户端 ID", text: $clientID)
          .accessibilityIdentifier("loginConfig.clientID")
        SecureField("客户端密钥", text: $secret)
          .accessibilityIdentifier("loginConfig.secret")
        SecureField("客户端哈希盐", text: $salt)
          .accessibilityIdentifier("loginConfig.salt")
        Button(restoresAccountsOnSave ? "保存并恢复账号" : "保存本机配置") {
          if let draft { save(draft) }
        }
        .disabled(draft == nil)
        .accessibilityIdentifier("loginConfig.save")
        if onMigrationSave == nil, session.loginSource == .device {
          Button("移除本机配置", role: .destructive) { confirmingRemoval = true }
        }
      } header: {
        Text("本机客户端配置")
      } footer: {
        if onMigrationSave == nil {
          Text("配置会写入本机钥匙串。已登录账号按客户端 ID 保存。")
        } else if restoresAccountsOnSave {
          Text("请填写旧账号对应的 Pixiv OAuth 客户端配置，保存后会验证待恢复账号。")
        } else {
          Text("保存旧账号对应的 Pixiv OAuth 客户端配置后，返回上一步即可恢复备份和账号。")
        }
      }
      .textInputAutocapitalization(.never)
      .autocorrectionDisabled()
    }
    .disabled(session.signingIn)
    .navigationTitle("Pixiv 登录配置")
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
      if profile != nil, let onMigrationSave {
        onMigrationSave()
      } else {
        feedback = profile == nil ? "已移除本机配置。" : "本机登录配置已保存。"
      }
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
