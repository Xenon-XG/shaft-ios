import CryptoKit
import PixShaftCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PublicChatView: View {
  @Environment(SessionStore.self) private var session

  var body: some View {
    ChatHome(owner: session.user?.id)
      .id(session.user?.id)
      .navigationTitle("Shaft 聊天")
  }
}

private func chatKey(_ chat: ShaftPublicChat, owner: Int64) -> String {
  "\(owner)@\(chat.endpoint.absoluteString)"
}

private struct ChatHome: View {
  let owner: Int64?
  @AppStorage("shaftPublicChatService.v1") private var endpoint = ""
  @State private var editing = false
  @State private var connection: ShaftChatSession?
  @State private var storage: ShaftCredentialStorage?
  @State private var keychainError: String?

  var body: some View {
    Group {
      if let chat = ShaftPublicChat(endpoint: endpoint) {
        let active = connection?.chat.endpoint == chat.endpoint ? connection : nil
        ChatInbox(chat: chat, owner: owner, connection: active, keychainError: keychainError,
                  configure: { editing = true })
          .id(active?.id)
          .scrollContentBackground(.hidden)
      } else {
        VStack(spacing: 12) {
          ShaftStatus(title: "连接 Shaft 聊天", icon: "bubble.left.and.bubble.right",
                      message: "输入服务地址即可阅读公共消息。登录并连接聊天账号后可以发言和查看私信。")
          Button("连接聊天服务", systemImage: "link") { editing = true }
            .buttonStyle(ShaftPrimaryButton())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .background(ShaftTheme.background)
    .onChange(of: endpoint, initial: true) { loadConnection() }
    .toolbar {
      if !endpoint.isEmpty {
        ToolbarItem(placement: .topBarTrailing) {
          Button { editing = true } label: { Label("聊天服务", systemImage: "gearshape") }
        }
      }
    }
    .sheet(isPresented: $editing) {
      ChatSettings(owner: owner, endpoint: endpoint, storage: storage) { address in
        if endpoint == address { loadConnection() } else { endpoint = address }
      }
    }
  }

  private func loadConnection() {
    if let connection { Task { await connection.close() } }
    storage?.deactivate()
    storage = nil
    connection = nil
    keychainError = nil
    guard let owner, let chat = ShaftPublicChat(endpoint: endpoint) else { return }
    do {
      let key = chatKey(chat, owner: owner)
      let stored = try EndpointKeychain.read(.chat, account: key)
      guard !stored.isEmpty else { return }
      if let credential = try? JSONDecoder().decode(ShaftServiceCredential.self, from: Data(stored.utf8)) {
        let store = ShaftCredentialStorage(key: key, service: .chat)
        storage = store
        connection = ShaftChatSession(chat: chat, accountID: owner, sourceCredential: credential, persist: store.save)
        if connection == nil { throw ShaftChatError.sourceSession }
      } else {
        connection = ShaftChatSession(chat: chat, accountID: owner, signingKey: stored)
      }
    } catch { keychainError = error.localizedDescription }
  }
}

private struct ChatSettings: View {
  @Environment(\.dismiss) private var dismiss
  let owner: Int64?
  let endpoint: String
  let storage: ShaftCredentialStorage?
  let onSave: (String) -> Void
  private enum Access { case guest, session, key }
  @State private var access: Access = .guest
  @State private var selectingFile = false
  @State private var selectedFile: URL?
  @State private var credential: ShaftServiceCredential?
  @State private var importedSession = false
  @State private var filename: String?
  @State private var address = ""
  @State private var signingKey = ""
  @State private var failure: String?
  @State private var saving = false

  private var chat: ShaftPublicChat? { ShaftPublicChat(endpoint: address) }

  var body: some View {
    NavigationStack {
      Form {
        Section("聊天服务地址") {
          TextField("HTTPS 根地址", text: $address)
            .textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL)
        }
        if let owner {
          Section {
            Picker("连接方式", selection: $access) {
              Text("只读").tag(Access.guest)
              Text("会话文件").tag(Access.session)
              Text("签名密钥").tag(Access.key)
            }
            .pickerStyle(.segmented)
            if access == .key {
              SecureField("聊天签名密钥", text: $signingKey)
                .textInputAutocapitalization(.never).autocorrectionDisabled()
            } else if access == .session {
              Button("选择会话 JSON", systemImage: "doc.badge.plus") { selectingFile = true }
                .disabled(chat?.endpoint.path.isEmpty != true)
              if let filename {
                Label(filename, systemImage: "checkmark.circle").lineLimit(2)
              }
              if selectedFile != nil { ProgressView("正在验证文件…") }
            }
          } header: {
            Text("Pixiv ID \(String(owner))")
          } footer: {
            switch access {
            case .guest: Text("只读模式可以浏览公开消息。保存后会移除本账号在此地址的聊天凭据。")
            case .session: Text("使用服务方为当前账号签发的 Shaft 源码授权会话。请填写对应的 HTTPS 根地址，凭据将存入钥匙串并自动续期。")
            case .key: Text("使用聊天服务提供的签名密钥，按账号和服务地址存入本机钥匙串。")
            }
          }
        }
        if let failure { Text(failure).font(.footnote).foregroundStyle(.secondary) }
        if !endpoint.isEmpty {
          Button("断开连接", role: .destructive) { disconnect() }
        }
      }
      .onAppear { address = endpoint }
      .onChange(of: chat?.endpoint, initial: true) { loadStoredAccess() }
      .disabled(saving || selectedFile != nil)
      .fileImporter(isPresented: $selectingFile, allowedContentTypes: [.data]) { result in
        do { selectedFile = try result.get() }
        catch { if (error as? CocoaError)?.code != .userCancelled { failure = error.localizedDescription } }
      }
      .task(id: selectedFile) {
        guard let selectedFile, let owner, let chat else { return }
        defer { self.selectedFile = nil }
        do {
          let input = try await ShaftServiceCredential.readSession(at: selectedFile, accountID: owner)
          guard ShaftChatSession(chat: chat, accountID: owner, sourceCredential: input) != nil else {
            throw ShaftChatError.sourceSession
          }
          credential = input
          importedSession = true
          filename = selectedFile.lastPathComponent
          failure = nil
        } catch {
          if !Task.isCancelled { failure = error.localizedDescription }
        }
      }
      .navigationTitle("聊天服务").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          if saving {
            ProgressView()
          } else {
            Button("连接") { saving = true }.disabled(!canSave)
          }
        }
      }
      .task(id: saving) { if saving { await save() } }
    }
  }

  private var canSave: Bool {
    guard chat != nil, selectedFile == nil else { return false }
    switch access {
    case .guest: return true
    case .key: return !signingKey.isEmpty
    case .session: return credential != nil
    }
  }

  private func loadStoredAccess() {
    access = .guest
    signingKey = ""
    credential = nil
    importedSession = false
    filename = nil
    failure = nil
    guard let owner, let chat else { return }
    do {
      let stored = try EndpointKeychain.read(.chat, account: chatKey(chat, owner: owner))
      guard !stored.isEmpty else { return }
      if let saved = try? JSONDecoder().decode(ShaftServiceCredential.self, from: Data(stored.utf8)) {
        credential = saved
        filename = "已保存的授权会话"
        access = .session
      } else {
        signingKey = stored
        access = .key
      }
    } catch { failure = error.localizedDescription }
  }

  private func save() async {
    defer { saving = false }
    guard let chat else { return }
    do {
      if let owner {
        let key = chatKey(chat, owner: owner)
        let existing = endpoint == chat.endpoint.absoluteString ? storage : nil
        switch access {
        case .guest, .key:
          if access == .key {
            guard let candidate = ShaftChatSession(chat: chat, accountID: owner, signingKey: signingKey) else {
              throw ShaftChatError.configuration
            }
            _ = try await candidate.conversations()
            try Task.checkCancellation()
          }
          existing?.deactivate()
          try EndpointKeychain.write(access == .key ? signingKey : "", service: .chat, account: key)
        case .session:
          if importedSession, let credential {
            try await verifyAndStore(credential, owner: owner, chat: chat, key: key, existing: existing)
          }
        }
      }
      onSave(chat.endpoint.absoluteString)
      dismiss()
    } catch {
      if !Task.isCancelled { failure = error.localizedDescription }
    }
  }

  private func verifyAndStore(
    _ input: ShaftServiceCredential, owner: Int64, chat: ShaftPublicChat, key: String,
    existing: ShaftCredentialStorage?
  ) async throws {
    // A refresh can rotate a token before validation finishes. Keep its retry ID and
    // replacement in a separate keychain entry until the inbox confirms the account.
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    let digest = SHA256.hash(data: try encoder.encode(input)).map { String(format: "%02x", $0) }.joined()
    let pending = ShaftCredentialStorage(key: "pending.\(key).\(digest)", service: .chat)
    let credential = try pending.load() ?? input
    guard let candidate = ShaftChatSession(
      chat: chat, accountID: owner, sourceCredential: credential, persist: pending.save)
    else { throw ShaftChatError.sourceSession }
    _ = try await candidate.conversations()
    try Task.checkCancellation()
    let verified = try pending.load() ?? credential
    if let existing {
      try existing.replace(with: verified)
    } else {
      try ShaftCredentialStorage(key: key, service: .chat).save(verified)
    }
    try? pending.remove()
  }

  private func disconnect() {
    do {
      if let storage {
        try storage.remove()
      } else if let owner, let old = ShaftPublicChat(endpoint: endpoint) {
        try EndpointKeychain.write("", service: .chat, account: chatKey(old, owner: owner))
      }
      onSave("")
      dismiss()
    } catch { failure = error.localizedDescription }
  }
}

private struct ChatInbox: View {
  let chat: ShaftPublicChat
  let owner: Int64?
  let connection: ShaftChatSession?
  let keychainError: String?
  let configure: () -> Void
  @State private var rooms: [ShaftChatConversation] = []
  @State private var cursor: String?
  @State private var loading = false
  @State private var error: String?
  @State private var failedPage: String?

  var body: some View {
    List {
      NavigationLink {
        ChatTimeline(chat: chat, connection: connection, room: nil)
      } label: {
        Label("公开聊天室", systemImage: "bubble.left.and.bubble.right")
          .frame(minHeight: 44)
      }
      Section("私信") {
        if let connection {
          conversations(connection)
        } else if owner != nil {
          Button("连接聊天账号", systemImage: "key", action: configure)
          if let keychainError { Text(keychainError).foregroundStyle(.secondary) }
        } else {
          NavigationLink { AccountsView() } label: { Label("登录 Pixiv 后使用私信", systemImage: "person.circle") }
        }
      }
    }
    .task { await load() }
    .refreshable { await load() }
  }

  @ViewBuilder
  private func conversations(_ connection: ShaftChatSession) -> some View {
    ForEach(rooms) { room in
      NavigationLink {
        ChatTimeline(chat: connection.chat, connection: connection, room: room)
      } label: {
        HStack(spacing: 12) {
          Image(systemName: "person.crop.circle.fill").font(.title).foregroundStyle(.tint)
          VStack(alignment: .leading, spacing: 5) {
            HStack {
              Text(room.name).font(.headline).lineLimit(1)
              Spacer()
              if let date = room.date {
                Text(date, format: .dateTime.month().day().hour().minute())
                  .font(.caption).foregroundStyle(.secondary)
              }
            }
            HStack {
              Text(room.preview ?? "查看消息").font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
              Spacer()
              if room.unread > 0 {
                Text(room.unread > 99 ? "99+" : String(room.unread))
                  .font(.caption.bold()).padding(.horizontal, 7).padding(.vertical, 2)
                  .foregroundStyle(ShaftTheme.onAccent).background(ShaftTheme.accent, in: Capsule())
                  .accessibilityLabel("\(room.unread) 条未读")
              }
            }
          }
        }
        .frame(minHeight: 48)
      }
    }
    if loading {
      ProgressView("正在加载会话…")
    } else if let error {
      ShaftStatus(title: "无法加载私信", icon: "wifi.exclamationmark", message: error) {
        Task { await load(cursor: failedPage) }
      }
    } else if cursor != nil {
      Button("更多会话", systemImage: "chevron.down") { Task { await load(cursor: cursor) } }
    } else if rooms.isEmpty {
      Text("暂无私信").foregroundStyle(.secondary)
    }
  }

  private func load(cursor: String? = nil) async {
    guard let connection, !loading else { return }
    loading = true
    error = nil
    defer { loading = false }
    do {
      let page = try await connection.conversations(cursor: cursor)
      try Task.checkCancellation()
      let previous = cursor == nil ? [] : rooms
      let seen = Set(previous.map(\.id))
      rooms = previous + page.conversations.filter { !seen.contains($0.id) }
      self.cursor = page.nextCursor
    } catch {
      if !Task.isCancelled { failedPage = cursor; self.error = error.localizedDescription }
    }
  }
}

private struct ChatTimeline: View {
  @Environment(SessionStore.self) private var session
  let chat: ShaftPublicChat
  let connection: ShaftChatSession?
  let room: ShaftChatConversation?

  var body: some View {
    Group {
      if let connection, session.user?.id != connection.accountID {
        ContentUnavailableView("聊天账号已切换", systemImage: "person.crop.circle",
                               description: Text("请返回聊天列表查看当前账号的会话。"))
      } else {
        ChatRoom(chat: chat, connection: connection, room: room)
      }
    }
    .background(ShaftTheme.background)
    .navigationTitle(room?.name ?? "公开聊天室")
    .navigationBarTitleDisplayMode(.inline)
  }
}

private struct ChatRoom: View {
  @Environment(\.scenePhase) private var phase
  let chat: ShaftPublicChat
  let connection: ShaftChatSession?
  let room: ShaftChatConversation?
  @State private var messages: [PublicChatMessage] = []
  @State private var loading = false
  @State private var hasOlder = false
  @State private var failedOlder = false
  @State private var historyError: String?
  @State private var socket: ShaftChatSocket?
  @State private var reconnect = 0
  @State private var socketError: String?
  @State private var enabled = false
  @State private var atBottom = true
  @State private var newMessages = false
  @State private var lastRead: Int64 = 0
  @State private var quoteUnavailable = false
  @State private var draft = ""
  @State private var reply: PublicChatMessage?
  @State private var stickerID: Int64?
  @State private var choosingSticker = false
  @State private var outgoing: ShaftChatDraft?
  @State private var sending = false
  @State private var sendError: String?
  @FocusState private var typing: Bool

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 12) {
          historyHeader(proxy)
          ForEach(messages, id: \.messageKey) { message in
            bubble(message, proxy: proxy).id(message.messageKey)
          }
          Color.clear.frame(height: 1).id("bottom")
            .onAppear { atBottom = true; newMessages = false }
            .onDisappear { atBottom = false }
        }
        .padding(.horizontal, 16).padding(.top, 12)
        .frame(maxWidth: 720).frame(maxWidth: .infinity)
      }
      .scrollDismissesKeyboard(.interactively)
      .defaultScrollAnchor(.bottom)
      .overlay(alignment: .bottom) {
        if newMessages && !atBottom {
          Button("新消息", systemImage: "arrow.down") { proxy.scrollTo("bottom", anchor: .bottom) }
            .buttonStyle(.borderedProminent).clipShape(Capsule()).padding()
        }
      }
      .safeAreaInset(edge: .bottom) {
        if connection != nil { composer }
      }
      .refreshable { await load(proxy: proxy) }
      .task { await load(proxy: proxy) }
      .task(id: phase == .active ? reconnect : nil) {
        if phase == .active, let connection { await listen(connection, proxy: proxy) }
      }
      .task(id: sending ? outgoing?.id : nil) {
        if sending, let outgoing, let socket { await send(outgoing, via: socket) }
      }
      .task(id: atBottom && phase == .active ? messages.last?.messageKey : nil) {
        if atBottom, phase == .active { await updateReadPosition() }
      }
    }
    .alert("原消息不在已加载的记录中", isPresented: $quoteUnavailable) {
      Button("好", role: .cancel) {}
    }
    .sheet(isPresented: $choosingSticker) {
      PlazaStickerPicker(selected: []) { selection in
        if case .sticker(let id) = selection { stickerID = id }
      }
    }
  }

  @ViewBuilder
  private func historyHeader(_ proxy: ScrollViewProxy) -> some View {
    if let historyError {
      ShaftStatus(title: "聊天记录加载失败", icon: "wifi.exclamationmark", message: historyError) {
        Task { await load(older: failedOlder, proxy: proxy) }
      }
    } else if loading {
      ProgressView("加载消息…").frame(minHeight: 44)
    } else if hasOlder {
      Button("更早消息", systemImage: "chevron.up") {
        Task { await load(older: true, proxy: proxy) }
      }.frame(minHeight: 44)
    } else if messages.isEmpty {
      ShaftStatus(title: "暂时没有消息", icon: "bubble.left")
    }
  }

  private func bubble(_ message: PublicChatMessage, proxy: ScrollViewProxy) -> some View {
    let mine = connection?.accountID == message.uid
    return VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        NavigationLink(value: ArtistRoute(id: message.uid)) {
          Text(mine ? "我" : message.author).font(.subheadline.bold()).lineLimit(1)
        }
        Text(message.date, format: .dateTime.month().day().hour().minute())
          .font(.caption).foregroundStyle(ShaftTheme.muted)
        if message.canReply && enabled {
          Button {
            reply = message
            typing = true
          } label: {
            Label("回复", systemImage: "arrowshape.turn.up.left")
              .labelStyle(.iconOnly).frame(minWidth: 36, minHeight: 36)
          }
          .disabled(sending)
        }
      }
      if let quote = message.reply {
        Button {
          if let id = quote.clientID, let original = messages.first(where: { $0.uid == quote.uid && $0.clientID == id }) {
            withAnimation { proxy.scrollTo(original.messageKey, anchor: .center) }
          } else { quoteUnavailable = true }
        } label: {
          Text("\(quote.name ?? "用户 \(quote.uid)") · \(quote.text ?? "原消息已移除")")
            .font(.caption).foregroundStyle(ShaftTheme.muted).lineLimit(3).padding(7)
            .background(ShaftTheme.border.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.plain)
      }
      if let text = message.text, !text.isEmpty, !(text == "[贴纸]" && message.stickerID != nil) {
        Text(text).textSelection(.enabled)
      }
      if let id = message.artworkID, id > 0 {
        NavigationLink(value: ArtworkRoute.id(id)) { Label("作品 \(id)", systemImage: "photo") }
      }
      if let sticker = message.stickerID {
        PlazaStickerIcon(id: sticker, animated: true).frame(width: 60, height: 60)
      }
      if message.hasAttachment == true { Label("图片附件", systemImage: "photo.on.rectangle").font(.caption) }
    }
    .padding(12)
    .background(mine ? ShaftTheme.placeholder : ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 16))
    .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(ShaftTheme.border.opacity(0.7)) }
    .contextMenu {
      if let text = message.text {
        Button("复制", systemImage: "doc.on.doc") { UIPasteboard.general.string = text }
      }
    }
    .padding(mine ? .leading : .trailing, 34)
    .frame(maxWidth: .infinity, alignment: mine ? .trailing : .leading)
  }

  private var composer: some View {
    VStack(spacing: 6) {
      if let socketError {
        HStack {
          Text(socketError).font(.footnote)
          Spacer()
          Button("重新连接") { reconnect += 1 }
        }
      } else if socket == nil {
        ProgressView("正在连接聊天服务…")
      } else if !enabled {
        Text("公共聊天室当前已关闭发言").font(.footnote)
      }
      if let sendError { Text(sendError).font(.footnote).foregroundStyle(.secondary) }
      if let reply {
        HStack {
          Text("回复 \(reply.author) · \(reply.text ?? "消息")").font(.footnote).lineLimit(1)
          Spacer()
          Button { self.reply = nil } label: { Label("取消回复", systemImage: "xmark.circle.fill") }
            .labelStyle(.iconOnly).disabled(sending)
        }
      }
      if let stickerID {
        HStack {
          PlazaStickerIcon(id: stickerID).frame(width: 44, height: 44)
          Button { self.stickerID = nil } label: { Label("移除贴纸", systemImage: "xmark.circle.fill") }
            .labelStyle(.iconOnly).disabled(sending)
          Spacer()
        }
      }
      HStack(alignment: .bottom, spacing: 6) {
        Button { choosingSticker = true } label: {
          Label("添加贴纸", systemImage: "face.smiling").labelStyle(.iconOnly)
            .font(.title2).frame(width: 44, height: 44)
        }
        .disabled(sending)
        TextField("输入消息", text: $draft, axis: .vertical)
          .focused($typing).lineLimit(1...5).padding(.horizontal, 12).padding(.vertical, 10)
          .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 18))
          .disabled(sending)
        Button { prepareSend() } label: {
          Group {
            if sending { ProgressView() }
            else { Image(systemName: "arrow.up.circle.fill").font(.largeTitle) }
          }.frame(width: 44, height: 44)
        }
        .accessibilityLabel("发送消息")
        .disabled(!enabled || socket == nil || sending || draft.utf16.count > 2048 ||
                  (draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && stickerID == nil))
      }
      if draft.utf16.count > 1900 {
        Text("\(draft.utf16.count) / 2048").font(.caption).foregroundStyle(.secondary)
      }
    }
    .padding(.horizontal, 12).padding(.vertical, 8)
    .background(.regularMaterial)
  }

  private func prepareSend() {
    let candidate = ShaftChatDraft(text: draft, replyingTo: reply, stickerID: stickerID)
    if candidate.text != outgoing?.text || candidate.reply?.messageKey != outgoing?.reply?.messageKey ||
       candidate.stickerID != outgoing?.stickerID {
      outgoing = candidate
    }
    sendError = nil
    sending = true
  }

  private func send(_ outgoing: ShaftChatDraft, via socket: ShaftChatSocket) async {
    do {
      try await socket.send(outgoing)
      try await Task.sleep(for: .seconds(10))
      guard self.outgoing?.id == outgoing.id else { return }
      sendError = "尚未收到发送回执，可再次点发送重试。"
      sending = false
    } catch {
      if !Task.isCancelled, self.outgoing?.id == outgoing.id {
        sendError = error.localizedDescription
        sending = false
      }
    }
  }

  private func acknowledge(_ message: PublicChatMessage) {
    guard let outgoing, message.uid == connection?.accountID, message.clientID == outgoing.id else { return }
    if outgoing.text == draft.trimmingCharacters(in: .whitespacesAndNewlines),
      outgoing.reply?.messageKey == reply?.messageKey, outgoing.stickerID == stickerID {
      draft = ""
      reply = nil
      stickerID = nil
    }
    self.outgoing = nil
    sending = false
    sendError = nil
  }

  private func listen(_ connection: ShaftChatSession, proxy: ScrollViewProxy) async {
    socketError = nil
    do {
      let (live, allowed) = try await connection.connect(to: room)
      defer {
        live.close()
        if socket === live {
          socket = nil
          enabled = false
          sending = false
        }
      }
      try await withTaskCancellationHandler {
        try Task.checkCancellation()
        enabled = allowed
        socket = live
        if !messages.isEmpty { await load(proxy: proxy) }
        while true {
          let event = try await live.next()
          try Task.checkCancellation()
          switch event {
          case .message(let message):
            acknowledge(message)
            guard !messages.contains(where: { $0.messageKey == message.messageKey }) else { continue }
            let scroll = atBottom || message.uid == connection.accountID
            messages.append(message)
            if scroll { await Task.yield(); proxy.scrollTo("bottom", anchor: .bottom) }
            else { newMessages = true }
          case .publicSending(let allowed):
            enabled = allowed
          case .failure(let clientID, let reason):
            if clientID == nil || clientID == outgoing?.id {
              sendError = reason
              sending = false
            }
          }
        }
      } onCancel: { live.close() }
    } catch {
      if !Task.isCancelled { socketError = error.localizedDescription }
    }
  }

  private func load(older: Bool = false, proxy: ScrollViewProxy) async {
    guard !loading else { return }
    loading = true
    historyError = nil
    defer { loading = false }
    let anchor = messages.first
    do {
      let page = try await fetch(before: older ? anchor?.id : nil)
      try Task.checkCancellation()
      let known = Set(messages.map(\.messageKey))
      if older {
        let additions = page.filter { !known.contains($0.messageKey) }
        messages.insert(contentsOf: additions, at: 0)
        hasOlder = !additions.isEmpty
        if let anchor, !additions.isEmpty { await Task.yield(); proxy.scrollTo(anchor.messageKey, anchor: .top) }
      } else {
        page.forEach(acknowledge)
        let incoming = Set(page.map(\.messageKey))
        let live = messages.filter {
          ($0.id == 0 || $0.id > (page.last?.id ?? 0)) && !incoming.contains($0.messageKey)
        }
        let previous = messages.filter { $0.id > 0 && $0.id < (page.first?.id ?? 0) && !incoming.contains($0.messageKey) }
        let overlaps = page.contains { known.contains($0.messageKey) }
        messages = (overlaps ? previous : []) + page + live
        if !overlaps { hasOlder = !page.isEmpty }
        if anchor == nil || atBottom { await Task.yield(); proxy.scrollTo("bottom", anchor: .bottom) }
      }
    } catch {
      if !Task.isCancelled { failedOlder = older; historyError = error.localizedDescription }
    }
  }

  private func fetch(before: Int64?) async throws -> [PublicChatMessage] {
    if let room {
      guard let connection else { throw ShaftChatError.invalidRoom }
      return try await connection.messages(in: room, before: before)
    }
    return try await chat.messages(before: before)
  }

  private func updateReadPosition() async {
    guard let connection, let room, let latest = messages.last else { return }
    do {
      var id = latest.id
      if id == 0 {
        // Live messages can precede the history write. Resolve only the visible message.
        try await Task.sleep(for: .milliseconds(650))
        let page = try await connection.messages(in: room)
        guard let persisted = page.first(where: { $0.messageKey == latest.messageKey }) else { return }
        id = persisted.id
      }
      try Task.checkCancellation()
      guard atBottom, latest.messageKey == messages.last?.messageKey, id > lastRead else { return }
      try await connection.markRead(room, through: id)
      lastRead = id
    } catch {
      // A failed read receipt must not hide messages or disable sending.
    }
  }
}
