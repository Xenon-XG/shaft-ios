import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

struct AccountsView: View {
  @Environment(SessionStore.self) private var session
  @State private var deleting: PixivTokens.User?
  @State private var exportUser: PixivTokens.User?
  @State private var exportFile: BinaryExportFile?
  @State private var exportName = ""
  @State private var exporting = false
  @State private var feedback: String?

  var body: some View {
    List {
      Section("浏览身份") {
        guestRow
        ForEach(session.accounts, id: \.id) { account in
          accountRow(account)
            .swipeActions(allowsFullSwipe: false) {
              Button("移除", systemImage: "trash", role: .destructive) { deleting = account }
            }
        }
      }
      .disabled(session.signingIn)
      Section {
        if session.signingIn {
          ProgressView("正在登录…")
        } else if session.canSignIn {
          Button("通过 Pixiv 登录", systemImage: "safari") { Task { await session.signIn() } }
          Button("注册 Pixiv 账号", systemImage: "person.badge.plus") {
            Task { await session.signIn(creatingAccount: true) }
          }
        } else {
          configurationLink
        }
        NavigationLink { QRLoginView() } label: {
          Label("扫码或 PIN 登录", systemImage: "qrcode")
        }
        .disabled(session.signingIn)
        .accessibilityIdentifier("accounts.qrLogin")
      } header: {
        Text(session.accounts.isEmpty ? "登录 Pixiv" : "添加账号")
      } footer: {
        if !session.canSignIn {
          Text("在应用内登录或注册需要 Pixiv OAuth 客户端配置。已有配置文件或旧备份，请前往「我的 → 设置 → 导入与迁移」。")
        } else {
          Text("旧账号和备份可在「我的 → 设置 → 导入与迁移」恢复。")
        }
      }
      if session.canSignIn {
        Section {
          configurationLink
        }
        .disabled(session.signingIn)
      } else {
        Section {
          Link(destination: URL(string: "https://www.pixiv.net/")!) {
            Label("打开 Pixiv 网页版", systemImage: "safari")
          }
        } footer: {
          Text("可以直接在浏览器登录和浏览。网页登录状态仅在浏览器中使用。")
        }
      }
      if let error = session.errorMessage {
        Label(error, systemImage: "exclamationmark.circle").font(.subheadline).foregroundStyle(.secondary)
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
      Button("移除", role: .destructive) { session.removeAccount(account.id) }
    } message: { account in
      let name = account.name.isEmpty ? "Pixiv ID \(account.id)" : account.name
      Text("移除 \(name) 会清除此账号尚未同步的收藏和关注。")
    }
    .confirmationDialog(
      "导出登录信息？", isPresented: Binding(
        get: { exportUser != nil }, set: { if !$0 { exportUser = nil } }
      ), titleVisibility: .visible, presenting: exportUser
    ) { account in
      Button("导出账号 JSON") {
        do {
          exportName = "Shaft-Account-\(account.id)"
          exportFile = BinaryExportFile(data: try session.accountDocument(for: account.id))
          exporting = true
        } catch {
          feedback = error.localizedDescription
        }
      }
      Button("取消", role: .cancel) {}
    } message: { account in
      Text("文件含有账号 \(account.id) 的刷新令牌，可用于登录。请保存在自己控制的设备上。")
    }
    .fileExporter(isPresented: $exporting, document: exportFile, contentType: .json,
                  defaultFilename: exportName) { result in
      exportFile = nil
      if case .failure(let error) = result { feedback = error.localizedDescription }
    }
    .alert("账号管理", isPresented: Binding(
      get: { feedback != nil }, set: { if !$0 { feedback = nil } }
    )) {
      Button("好", role: .cancel) {}
    } message: { Text(feedback ?? "") }
  }

  private var configurationLink: some View {
    NavigationLink { PixivLoginSettingsView() } label: {
      Label(session.canSignIn ? "Pixiv 登录配置" : "设置 Pixiv 登录配置", systemImage: "key")
    }
    .accessibilityIdentifier("accounts.configuration")
  }

  private var guestRow: some View {
    let current = session.user == nil
    return Button {
      if !current { session.switchAccount(to: nil) }
    } label: {
      HStack(spacing: 12) {
        Image(systemName: "person.crop.circle.dashed")
          .font(.title2).foregroundStyle(.tint)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
          Text("访客").foregroundStyle(.primary)
          Text("无需登录，浏览公开作品").font(.footnote).foregroundStyle(ShaftTheme.muted)
        }
        Spacer(minLength: 0)
        if current {
          Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
            .accessibilityHidden(true)
        }
      }
      .frame(minHeight: 48)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityLabel("访客")
    .accessibilityValue(current ? "当前浏览身份" : "无需登录")
    .accessibilityAddTraits(current ? .isSelected : [])
    .accessibilityIdentifier("accounts.guest")
  }

  private func accountRow(_ account: PixivTokens.User) -> some View {
    let current = session.user?.id == account.id
    let name = account.name.isEmpty ? "Pixiv 账号" : account.name
    return HStack(spacing: 12) {
      Button {
        if !current { session.switchAccount(to: account.id) }
      } label: {
        HStack(spacing: 12) {
          Image(systemName: current ? "person.crop.circle.fill" : "person.crop.circle")
            .font(.title2).foregroundStyle(.tint)
          VStack(alignment: .leading, spacing: 4) {
            Text(name).foregroundStyle(.primary)
            Text("ID \(account.id)").font(.footnote).foregroundStyle(ShaftTheme.muted)
          }
          Spacer(minLength: 0)
          if current {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
          }
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel(current ? "\(name)，当前账号" : "切换到 \(name)")
      .disabled(current)
      Menu {
        NavigationLink(value: ArtistRoute(id: account.id)) { Label("查看主页", systemImage: "person") }
        Button("复制账号名", systemImage: "doc.on.doc") { UIPasteboard.general.string = account.name }
          .disabled(account.name.isEmpty)
        Button("复制 ID", systemImage: "number") { UIPasteboard.general.string = String(account.id) }
        Button("导出登录信息", systemImage: "square.and.arrow.up") { exportUser = account }
        Button("移除此账号", systemImage: "trash", role: .destructive) { deleting = account }
      } label: {
        Image(systemName: "ellipsis.circle").frame(width: 44, height: 44)
      }
      .buttonStyle(.borderless)
      .accessibilityLabel("\(name) 的账号操作")
    }
  }
}

struct MigrationLink: View {
  @Environment(SessionStore.self) private var session
  var compact = false

  var body: some View {
    let count = session.pendingImports.accounts.count
    NavigationLink {
      ShaftMigrationView(pending: session.pendingImports.accounts)
    } label: {
      if compact {
        Label("导入与迁移", systemImage: "square.and.arrow.down")
      } else {
        BrowseRow(title: "导入与迁移", symbol: "square.and.arrow.down",
                  detail: count == 0 ? "Shaft 备份、旧账号和登录配置" : "\(count) 个账号待恢复，点此继续")
          .padding(.horizontal, 12)
          .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 14))
      }
    }
    .accessibilityIdentifier("migration.open")
  }
}

private struct ShaftMigrationView: View {
  private enum Prompt {
    case restore
    case configuration
    case discard

    var title: String {
      switch self {
      case .restore: "确认恢复？"
      case .configuration: "添加 Pixiv 登录配置"
      case .discard: "移除待恢复的账号？"
      }
    }
  }

  @ViewBuilder
  private var restoreExplanation: some View {
    if pendingAccounts.isEmpty {
      Text("将恢复此页列出的内容。")
    } else if hasLoginConfiguration {
      Text("将恢复本页内容，并向 Pixiv 验证待恢复的账号。")
    } else {
      Text("先恢复本机数据，待恢复的登录信息将保存在设备钥匙串。添加配置后，可以继续恢复 \(pendingAccounts.count) 个账号。")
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

  init(pending: [ShaftAccountImport.Account]) {
    _accounts = State(initialValue: pending)
  }

  private var pendingAccounts: [ShaftAccountImport.Account] {
    accounts.filter { !restoredAccounts.contains($0.id) }
  }

  private var queuedIDs: Set<UUID> {
    Set(session.pendingImports.accounts.map(\.id)).intersection(pendingAccounts.map(\.id))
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
    if pendingBackup { return "恢复全部" }
    if !accountFailures.isEmpty { return "重试未恢复的账号" }
    if appliedBackup || savedConfiguration || !restoredAccounts.isEmpty || !queuedIDs.isEmpty { return "继续恢复" }
    return "恢复全部"
  }

  var body: some View {
    Form {
      Section {
        Button("选择文件", systemImage: "folder") { selectFile() }
          .accessibilityIdentifier("migration.choose")
        if !hasPreview || (backup == nil && !queuedIDs.isEmpty) {
          NavigationLink { DeviceTransferView() } label: {
            Label("从 Android 设备接收", systemImage: "qrcode.viewfinder")
          }
          .accessibilityIdentifier("migration.transfer")
        }
        if selectedFile != nil { ProgressView("正在读取文件…") }
        if let filename { LabeledContent("最近选择", value: filename) }
      } footer: {
        if !hasPreview { Text("支持 Shaft 的 JSON、压缩备份和 Pixiv 登录配置。选择后可先预览。") }
      }

      if appliedBackup {
        Section { Label("本机数据已恢复", systemImage: "checkmark.circle.fill") }
      } else if let backup {
        backupSection(backup)
      }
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
    .scrollContentBackground(.hidden)
    .background(ShaftTheme.placeholder.opacity(0.45))
    .navigationTitle("导入与迁移")
    .navigationBarTitleDisplayMode(.inline)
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
    .alert("确认恢复？", isPresented: Binding(
      get: { if case .restore = prompt { return true }; return false },
      set: { if !$0, case .restore = prompt { prompt = nil } }
    )) {
      Button("取消", role: .cancel) {}
      Button("确认恢复", action: startRestore)
    } message: {
      restoreExplanation
    }
    .confirmationDialog(
      prompt?.title ?? "", isPresented: Binding(
        get: {
          switch prompt {
          case .configuration, .discard: true
          case .restore, nil: false
          }
        }, set: {
          if !$0 {
            switch prompt {
            case .configuration, .discard: prompt = nil
            case .restore, nil: break
            }
          }
        }
      ), titleVisibility: .visible, presenting: prompt
    ) { action in
      switch action {
      case .restore:
        EmptyView()
      case .configuration:
        Button("选择配置文件") { selectFile(forLogin: true) }
        Button("手动填写配置") { showingManualLogin = true }
        if !pendingBackup && queuedIDs.count < pendingAccounts.count {
          Button("先保存全部到本机钥匙串") {
            do {
              try session.queueImports(pendingAccounts)
              message = "已保存待恢复的账号。下次打开「导入与迁移」即可继续。"
            } catch {
              message = "无法保存待恢复的账号。请解锁设备后重试。"
            }
          }
        }
      case .discard:
        Button("确认移除", role: .destructive) { discardPending() }
      }
      Button("取消", role: .cancel) {}
    } message: { action in
      switch action {
      case .restore:
        restoreExplanation
      case .discard:
        Text("仅从本机钥匙串移除待恢复的登录信息。已恢复的资料和已登录账号会保留。")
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
      if let saved = backup.readLater { LabeledContent("稍后再看", value: String(saved.count)) }
      if let dictionary = backup.synonyms {
        LabeledContent("同义词词典", value: String(dictionary.targets.count))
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
      HStack {
        Text("Pixiv 账号")
        Spacer()
        if !queuedIDs.isEmpty {
          Button("移除待恢复账号", systemImage: "trash") { prompt = .discard }
            .labelStyle(.iconOnly)
            .frame(minWidth: 44, minHeight: 44)
            .accessibilityIdentifier("migration.discard")
        }
      }
    } footer: {
      if !queuedIDs.isEmpty {
        Text("待恢复的登录信息保存在本机钥匙串，可稍后回来继续。")
      } else if !pendingAccounts.isEmpty {
        Text(hasLoginConfiguration
             ? "点按待恢复的账号可以确认批量恢复。"
             : "点按待配置的账号可添加登录配置，也可以先恢复本机数据。")
      }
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

  private func discardPending() {
    let ids = queuedIDs
    do {
      try session.forgetImports(ids)
      accounts.removeAll { ids.contains($0.id) }
      accountFailures = accountFailures.filter { !ids.contains($0.key) }
    } catch {
      message = error.localizedDescription
    }
  }

  private func markRestored(_ account: ShaftAccountImport.Account) {
    restoredAccounts.insert(account.id)
    accountFailures[account.id] = nil
    do { try session.forgetImports([account.id]) }
    catch { message = "账号已登录，清理待恢复记录失败。请稍后重试。" }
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
        markRestored(account)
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
    do {
      try session.queueImports(pendingAccounts)
    } catch {
      message = "无法将待恢复的账号存入本机钥匙串。请解锁设备后重试。"
    }
    guard session.canSignIn else { return }
    // The Android export lists the most recently used account first.
    for account in pendingAccounts {
      if await session.restoreAccount(account) {
        markRestored(account)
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
