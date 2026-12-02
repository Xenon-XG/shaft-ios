import CryptoKit
import Foundation
import ImageIO
import Observation
import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class PlazaConnection {
  struct Interaction: Sendable {
    let liked: Bool
    let likeCount: Int
    let reactions: [ShaftPlazaReaction]

    init(_ post: ShaftPlazaPost) {
      liked = post.liked
      likeCount = post.likeCount
      reactions = post.postReactions
    }
  }

  private(set) var owner: Int64?
  private(set) var address = ShaftPlaza.officialEndpoint
  private(set) var revision = UUID()
  private(set) var client: ShaftPlaza?
  private(set) var failure: String?
  private(set) var interactions: [Int64: Interaction] = [:]
  private(set) var pendingInteractions: Set<Int64> = []
  private(set) var mutationRevision = 0
  private(set) var blockedIDs: Set<Int64> = []
  private(set) var updatingBlocks = false
  private(set) var safetyRevision = 0
  private(set) var contentRevision = 0
  private(set) var deletedIDs: Set<Int64> = []
  private(set) var deletingIDs: Set<Int64> = []
  @ObservationIgnored private var storage: ShaftCredentialStorage?

  func select(_ id: Int64?) {
    guard owner != id else { return }
    reset()
    owner = id
    address = ShaftPlaza.officialEndpoint
    guard let id, let saved = UserDefaults.standard.string(forKey: key(id)) else { return }
    address = saved
    do {
      let storage = credentialStorage(owner: id, endpoint: saved)
      guard let credential = try storage.load() else { return }
      client = try makeClient(saved, owner: id, credential: credential, storage: storage)
      self.storage = storage
    } catch {
      failure = error.localizedDescription
    }
  }

  func connect(_ endpoint: String, file: URL, owner: Int64) async throws {
    let scope = revision
    guard owner == self.owner else { throw CancellationError() }
    let credential = try await ShaftServiceCredential.readSession(at: file, accountID: owner)
    guard scope == revision, owner == self.owner else { throw CancellationError() }
    guard let candidate = ShaftServiceSession(endpoint: endpoint, accountID: owner, credential: credential)
    else { throw ShaftPlaza.Failure.invalidRequest }
    _ = try await ShaftPlaza(session: candidate).page(.timeline)
    try Task.checkCancellation()
    guard scope == revision, owner == self.owner else { throw CancellationError() }
    let endpoint = candidate.endpoint.absoluteString
    let nextStorage = credentialStorage(owner: owner, endpoint: endpoint)
    let next = try makeClient(endpoint, owner: owner, credential: credential, storage: nextStorage)
    let previous = storage
    if endpoint == address {
      // Serialize replacement with any in-flight credential renewal for this entry.
      try previous?.replace(with: credential)
      if previous == nil { try nextStorage.save(credential) }
    } else {
      try nextStorage.save(credential)
      do { try previous?.remove() } catch {
        try? nextStorage.remove()
        throw error
      }
    }
    reset()
    address = endpoint
    UserDefaults.standard.set(endpoint, forKey: key(owner))
    storage = nextStorage
    client = next
  }

  func disconnect(owner: Int64, scope: UUID) throws {
    guard owner == self.owner, scope == revision else { throw CancellationError() }
    try storage?.remove()
    UserDefaults.standard.removeObject(forKey: key(owner))
    reset()
    address = ShaftPlaza.officialEndpoint
  }

  func interact(
    post id: Int64, scope: UUID, using action: (ShaftPlaza) async throws -> ShaftPlazaPost
  ) async throws {
    guard scope == revision, let client, pendingInteractions.insert(id).inserted else { return }
    defer { if scope == revision { pendingInteractions.remove(id) } }
    let post = try await action(client)
    guard scope == revision else { throw CancellationError() }
    interactions[id] = Interaction(post)
    mutationRevision += 1
  }

  func reconcileInteractions(_ posts: [ShaftPlazaPost], at startingRevision: Int) {
    guard startingRevision == mutationRevision else { return }
    for post in posts where !pendingInteractions.contains(post.id) && interactions[post.id] != nil {
      interactions[post.id] = Interaction(post)
    }
  }

  func blockedUsers(scope: UUID) async throws -> [ShaftPlazaBlockedUser] {
    guard scope == revision, let client, !updatingBlocks else { throw CancellationError() }
    let snapshot = safetyRevision
    let users = try await client.blockedUsers()
    try Task.checkCancellation()
    guard scope == revision, snapshot == safetyRevision, !updatingBlocks else { throw CancellationError() }
    blockedIDs = Set(users.map(\.uid))
    return users
  }

  func setBlocked(_ blocked: Bool, id: Int64, scope: UUID) async throws {
    guard scope == revision, let client, !updatingBlocks else { throw CancellationError() }
    updatingBlocks = true
    defer { if scope == revision { updatingBlocks = false } }
    try await client.setBlocked(blocked, user: id)
    guard scope == revision else { throw CancellationError() }
    if blocked {
      blockedIDs.insert(id)
    } else {
      blockedIDs.remove(id)
    }
    safetyRevision += 1
    contentRevision += 1
  }

  func publish(
    _ draft: ShaftPlazaDraft, name: String, policy: String, scope: UUID,
    attachments: [ShaftPlazaMedia], linkedArtwork: Artwork?
  ) async throws {
    guard scope == revision, let client else { throw CancellationError() }
    _ = try await client.publish(
      draft, displayName: name, acceptedPolicy: policy, attachments: attachments, linkedArtwork: linkedArtwork)
    guard scope == revision else { throw CancellationError() }
    contentRevision += 1
  }

  func delete(_ post: ShaftPlazaPost, scope: UUID) async throws {
    guard scope == revision, let client, deletingIDs.insert(post.id).inserted else { return }
    defer { if scope == revision { deletingIDs.remove(post.id) } }
    do { try await client.delete(post) }
    catch ShaftPlaza.Failure.http(404) { /* The intended deletion already took effect. */ }
    guard scope == revision else { throw CancellationError() }
    deletedIDs.insert(post.id)
    contentRevision += 1
  }

  private func reset() {
    storage?.deactivate()
    storage = nil
    if let client { Task { await client.close() } }
    client = nil
    interactions.removeAll()
    pendingInteractions.removeAll()
    mutationRevision = 0
    blockedIDs.removeAll()
    updatingBlocks = false
    safetyRevision = 0
    contentRevision = 0
    deletedIDs.removeAll()
    deletingIDs.removeAll()
    failure = nil
    revision = UUID()
  }

  private func key(_ owner: Int64) -> String { "shaftPlaza.v1.\(owner)" }

  private func credentialStorage(owner: Int64, endpoint: String) -> ShaftCredentialStorage {
    let digest = SHA256.hash(data: Data(endpoint.utf8)).map { String(format: "%02x", $0) }.joined()
    return ShaftCredentialStorage(key: "\(owner)-\(digest)", service: .plaza)
  }

  private func makeClient(
    _ endpoint: String, owner: Int64, credential: ShaftServiceCredential, storage: ShaftCredentialStorage
  ) throws -> ShaftPlaza {
    guard credential.canRenew, let session = ShaftServiceSession(
      endpoint: endpoint, accountID: owner, credential: credential, persist: { try storage.save($0) })
    else { throw ShaftPlaza.Failure.invalidRequest }
    return ShaftPlaza(session: session)
  }
}

struct ShaftPlazaView: View {
  @Environment(SessionStore.self) private var session
  @Environment(PlazaConnection.self) private var connection
  @State private var configuring = false
  @State private var showingBlocked = false
  @State private var myPosts = false

  var body: some View {
    Group {
      if let owner = session.user?.id, owner == connection.owner {
        if connection.client != nil {
          PlazaPostFeed(
            connection: connection, owner: owner, scope: connection.revision,
            query: myPosts ? .author(owner) : .timeline)
            .id(connection.revision)
        } else {
          VStack(spacing: 0) {
            ShaftStatus(title: "连接 Shaft 广场", icon: "bubble.left.and.bubble.right", message: connection.failure)
            Button("设置广场连接") { configuring = true }
              .buttonStyle(ShaftPrimaryButton())
          }
        }
      } else {
        ShaftStatus(title: "请先登录 Pixiv", icon: "person.crop.circle")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(ShaftTheme.background)
    .navigationTitle(myPosts && connection.client != nil ? "我的帖子" : "Shaft 广场")
    .toolbar {
      if session.user?.id != nil {
        ToolbarItem(placement: .topBarTrailing) {
          Menu("广场选项", systemImage: "ellipsis.circle") {
            if connection.client != nil {
              Button(myPosts ? "查看广场" : "查看我的帖子") { myPosts.toggle() }
              Button("已屏蔽的用户", systemImage: "person.crop.circle.badge.minus") { showingBlocked = true }
            }
            Button("广场连接", systemImage: "gearshape") { configuring = true }
          }
        }
      }
    }
    .onChange(of: session.user?.id) { _, _ in
      configuring = false
      showingBlocked = false
      myPosts = false
    }
    .sheet(isPresented: $configuring) {
      if let owner = session.user?.id, owner == connection.owner {
        PlazaConnectionView(connection: connection, owner: owner)
          .id(owner)
      }
    }
    .navigationDestination(isPresented: $showingBlocked) {
      if let owner = connection.owner {
        PlazaBlockedUsersView(connection: connection, owner: owner, scope: connection.revision)
      }
    }
  }
}

private struct PlazaConnectionView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(SessionStore.self) private var session
  let connection: PlazaConnection
  let owner: Int64
  @State private var address = ""
  @State private var importing = false
  @State private var operation: Task<Void, Never>?
  @State private var failure: String?

  var body: some View {
    NavigationStack {
      Form {
        Section {
          TextField("HTTPS 地址", text: $address)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
          Button("导入广场会话 JSON") { importing = true }
            .disabled(address.isEmpty)
        } footer: {
          Text("请使用广场服务为当前 Pixiv 账号签发的会话。导入时访问令牌须仍可用。")
        }
        if connection.client != nil {
          Button("断开连接", role: .destructive) {
            guard session.user?.id == owner else { return }
            do {
              try connection.disconnect(owner: owner, scope: connection.revision)
              dismiss()
            } catch { failure = error.localizedDescription }
          }
        }
        if operation != nil { ProgressView("正在验证会话…") }
        if let failure { Text(failure).foregroundStyle(.secondary) }
      }
      .disabled(operation != nil)
      .navigationTitle("广场连接")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
      }
    }
    .onAppear { address = connection.address }
    .onDisappear { operation?.cancel() }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
      switch result {
      case .success(let file):
        let endpoint = address
        failure = nil
        operation = Task {
          defer { operation = nil }
          guard session.user?.id == owner else { return }
          do {
            try await connection.connect(endpoint, file: file, owner: owner)
            if session.user?.id == owner { dismiss() }
          } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
      case .failure(let error): failure = error.localizedDescription
      }
    }
  }
}

private struct PlazaPostFeed: View {
  @Environment(SessionStore.self) private var session
  let connection: PlazaConnection
  let owner: Int64
  let scope: UUID
  let query: ShaftPlazaQuery
  var postID: Int64?
  @State private var model = FeedModel<ShaftPlazaQuery, ShaftPlazaPost>()
  @State private var post: ShaftPlazaPost?
  @State private var postFailure: String?
  @State private var composing = false

  private struct FeedIdentity: Hashable {
    let query: ShaftPlazaQuery
    let contentRevision: Int
  }

  private var visiblePosts: [ShaftPlazaPost] {
    model.items.filter { !connection.blockedIDs.contains($0.uid) && !connection.deletedIDs.contains($0.id) }
  }

  private var ownerIsBlocked: Bool {
    if case .author(let id) = query { return connection.blockedIDs.contains(id) }
    return post.map { connection.blockedIDs.contains($0.uid) } ?? false
  }

  var body: some View {
    Group {
      if active && ownerIsBlocked {
        ShaftStatus(title: "已屏蔽此用户", icon: "person.crop.circle.badge.minus")
      } else if active, let postID, connection.deletedIDs.contains(postID) {
        ShaftStatus(title: "帖子已删除", icon: "trash")
      } else if active {
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 14) {
            if let postID {
              if let post {
                PlazaPostCard(connection: connection, owner: owner, scope: scope, item: post, showsDetail: false)
                Text("回复").font(.headline).accessibilityAddTraits(.isHeader)
              } else if let postFailure {
                ShaftStatus(title: "无法加载帖子", icon: "wifi.exclamationmark", message: postFailure) {
                  Task { await loadPost(postID) }
                }
              } else {
                ProgressView("正在加载帖子…")
              }
            }
            if model.isLoading, visiblePosts.isEmpty {
              ProgressView("正在加载…").frame(maxWidth: .infinity).padding()
            } else if let error = model.error {
              ShaftStatus(title: "加载失败", icon: "wifi.exclamationmark", message: error) {
                Task { await refresh() }
              }
            } else if visiblePosts.isEmpty && (postID == nil || post != nil) {
              Text(postID == nil ? "还没有帖子" : "还没有回复")
                .foregroundStyle(.secondary).padding()
            }
            ForEach(visiblePosts) { item in
              PlazaPostCard(connection: connection, owner: owner, scope: scope, item: item)
            }
            if model.isLoadingMore {
              ProgressView("加载下一页…").frame(maxWidth: .infinity)
            } else if model.cursor != nil {
              if let error = model.pagingError { Text(error).foregroundStyle(.secondary) }
              Button(model.pagingError == nil ? "加载更多" : "重试下一页") {
                Task { await model.loadMore(query, session: session, usesAccount: false, using: load) }
              }
              .buttonStyle(ShaftPrimaryButton())
            }
          }
          .padding()
          .frame(maxWidth: 720)
          .frame(maxWidth: .infinity)
        }
        .refreshable { await refresh() }
        .task(id: FeedIdentity(query: query, contentRevision: connection.contentRevision)) { await refresh() }
      } else {
        ShaftStatus(title: "广场会话已切换", icon: "person.crop.circle")
      }
    }
    .background(ShaftTheme.background)
    .navigationTitle(title)
    .toolbar {
      if canCompose {
        ToolbarItem(placement: .topBarTrailing) {
          Button(postID == nil ? "发帖" : "回复", systemImage: "square.and.pencil") { composing = true }
        }
      }
    }
    .sheet(isPresented: $composing) {
      PlazaComposerView(connection: connection, owner: owner, scope: scope, replyTo: postID)
    }
  }

  private var canCompose: Bool {
    guard active, !ownerIsBlocked else { return false }
    if let postID { return post != nil && !connection.deletedIDs.contains(postID) }
    return query == .timeline || query == .author(owner)
  }

  private var title: String {
    switch query {
    case .timeline: "Shaft 广场"
    case .author(let id): id == owner ? "我的帖子" : "作者的帖子"
    case .replies: "帖子详情"
    }
  }

  private var active: Bool { session.user?.id == owner && connection.revision == scope }

  private func refresh() async {
    if let postID { await loadPost(postID) }
    guard active else { return }
    await model.load(
      query, session: session, contentRevision: connection.contentRevision, snapshot: nil,
      usesAccount: false, using: load)
  }

  private func loadPost(_ id: Int64) async {
    guard active, let client = connection.client else { return }
    postFailure = nil
    let startingRevision = connection.mutationRevision
    do {
      let item = try await client.post(id)
      try Task.checkCancellation()
      if active {
        connection.reconcileInteractions([item], at: startingRevision)
        post = item
      }
    } catch {
      if active, !Task.isCancelled { postFailure = error.localizedDescription }
    }
  }

  private func load(_ query: ShaftPlazaQuery, _ cursor: PageCursor?, _: PixivAccess?) async throws
    -> FeedBatch<ShaftPlazaPost>
  {
    guard active, let client = connection.client else { throw CancellationError() }
    let startingRevision = connection.mutationRevision
    let page = try await client.page(query, cursor: cursor)
    try Task.checkCancellation()
    guard active else { throw CancellationError() }
    connection.reconcileInteractions(page.items, at: startingRevision)
    return page
  }
}

private struct PlazaPostCard: View {
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  let connection: PlazaConnection
  let owner: Int64
  let scope: UUID
  let item: ShaftPlazaPost
  var showsDetail = true
  @State private var failure: String?
  @State private var showingReport = false
  @State private var showingStickers = false
  @State private var confirmingAction = false
  @State private var pendingAction: DestructiveAction?

  private enum DestructiveAction {
    case block, delete

    var title: String {
      switch self {
      case .block: "屏蔽此用户？"
      case .delete: "删除此条内容？"
      }
    }

    var button: String {
      switch self {
      case .block: "屏蔽"
      case .delete: "删除"
      }
    }
  }

  private var interaction: PlazaConnection.Interaction {
    connection.interactions[item.id] ?? .init(item)
  }
  private var liked: Bool { interaction.liked }
  private var likeCount: Int { interaction.likeCount }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      NavigationLink {
        PlazaPostFeed(connection: connection, owner: owner, scope: scope, query: .author(item.uid))
      } label: {
        HStack(spacing: 9) {
          PixivImage(url: item.avatar, maxPixels: 96, label: "", contentMode: .fill)
            .frame(width: 32, height: 32)
            .clipShape(Circle())
          Text(verbatim: item.displayName.isEmpty ? "Pixiv \(item.uid)" : item.displayName)
            .font(.subheadline.bold())
          Spacer()
          if item.createdAt > 0 {
            Text(item.date, style: .relative).font(.caption).foregroundStyle(.secondary)
          }
        }
      }
      .buttonStyle(.plain)
      if let title = item.title, !title.isEmpty { Text(verbatim: title).font(.headline) }
      if !item.text.isEmpty { Text(verbatim: item.text).textSelection(.enabled) }
      if let link = item.linkedWork {
        NavigationLink(value: link) { Label("查看关联的 Pixiv 内容", systemImage: "link") }
      }
      if !item.images.isEmpty {
        ForEach(Array(item.images.enumerated()), id: \.offset) { index, image in
          NavigationLink {
            PlazaAttachmentView(
              connection: connection, owner: owner, scope: scope, postID: item.id,
              author: item.uid, image: image)
          } label: {
            Label("查看图片 \(index + 1)", systemImage: "photo")
          }
        }
      } else if let artwork = item.linkedArtwork, preferences.filter.allows(artwork) {
        linkedPages(artwork)
      }
      if showsDetail { replyPreviews }
      if !interaction.reactions.isEmpty { reactions }
      HStack(spacing: 18) {
        Button {
          toggleLike()
        } label: {
          Label(String(likeCount), systemImage: liked ? "heart.fill" : "heart")
        }
        .accessibilityLabel(liked ? "取消点赞" : "点赞")
        .accessibilityValue(String(likeCount))
        .disabled(connection.pendingInteractions.contains(item.id))
        Button {
          showingStickers = true
        } label: {
          Label("添加表情", systemImage: "face.smiling").labelStyle(.iconOnly)
        }
        .disabled(connection.pendingInteractions.contains(item.id))
        if showsDetail {
          NavigationLink {
            PlazaPostFeed(
              connection: connection, owner: owner, scope: scope, query: .replies(item.id), postID: item.id)
          } label: {
            Label("\(item.replyCount) 条回复", systemImage: "bubble")
          }
        }
        Spacer()
        Menu {
          if item.uid == owner {
            Button(role: .destructive) {
              pendingAction = .delete
              confirmingAction = true
            } label: {
              Label("删除", systemImage: "trash")
            }
            .disabled(connection.deletingIDs.contains(item.id))
          } else {
            Button("举报", systemImage: "flag") { showingReport = true }
            Button(role: .destructive) {
              pendingAction = .block
              confirmingAction = true
            } label: {
              Label("屏蔽此用户", systemImage: "person.crop.circle.badge.minus")
            }
            .disabled(connection.updatingBlocks)
          }
        } label: {
          Label("帖子选项", systemImage: "ellipsis").labelStyle(.iconOnly)
        }
      }
      .buttonStyle(.borderless)
      if let failure { Text(failure).font(.footnote).foregroundStyle(.secondary) }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 16))
    .sheet(isPresented: $showingReport) {
      PlazaReportView(connection: connection, owner: owner, scope: scope, postID: item.id)
    }
    .sheet(isPresented: $showingStickers) {
      PlazaStickerPicker(selected: Set(interaction.reactions.filter(\.selected).map(\.id))) {
        toggleReaction($0)
      }
    }
    .confirmationDialog(
      pendingAction?.title ?? "", isPresented: $confirmingAction, titleVisibility: .visible,
      presenting: pendingAction
    ) { action in
      Button(action.button, role: .destructive) {
        switch action {
        case .block: block()
        case .delete: delete()
        }
      }
    } message: { action in
      if action == .block {
        Text("屏蔽后，广场会隐藏该用户的帖子和回复。你可以在「已屏蔽的用户」中解除屏蔽。")
      }
    }
  }

  private func delete() {
    failure = nil
    Task {
      guard session.user?.id == owner, connection.revision == scope else { return }
      do { try await connection.delete(item, scope: scope) }
      catch {
        if session.user?.id == owner, connection.revision == scope, !(error is CancellationError) {
          failure = error.localizedDescription
        }
      }
    }
  }

  private func block() {
    failure = nil
    Task {
      guard session.user?.id == owner, connection.revision == scope else { return }
      do { try await connection.setBlocked(true, id: item.uid, scope: scope) }
      catch {
        if session.user?.id == owner, connection.revision == scope, !(error is CancellationError) {
          failure = error.localizedDescription
        }
      }
    }
  }

  private func linkedPages(_ artwork: Artwork) -> some View {
    LazyVGrid(
      columns: [GridItem(.adaptive(minimum: 96, maximum: 220), spacing: 6)], spacing: 6
    ) {
      ForEach(Array(artwork.pages.enumerated()), id: \.offset) { index, page in
        NavigationLink(value: PixivWorkLink.artwork(artwork.id)) {
          PixivImage(url: page.image, maxPixels: 440, label: "关联作品第 \(index + 1) 页", contentMode: .fill)
            .frame(height: 104)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 9))
        }
        .buttonStyle(.plain)
      }
    }
  }

  @ViewBuilder private var replyPreviews: some View {
    let replies = item.replyPreviews.filter { !connection.blockedIDs.contains($0.uid) && !connection.deletedIDs.contains($0.id) }
    if !replies.isEmpty {
      NavigationLink {
        PlazaPostFeed(connection: connection, owner: owner, scope: scope, query: .replies(item.id), postID: item.id)
      } label: {
        VStack(alignment: .leading, spacing: 5) {
          ForEach(replies.prefix(3)) { reply in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
              Text(verbatim: reply.displayName.isEmpty ? "Pixiv \(reply.uid)" : reply.displayName)
                .fontWeight(.semibold)
              Text(verbatim: reply.text).foregroundStyle(.secondary)
            }
            .font(.footnote)
            .lineLimit(2)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 8))
      }
      .buttonStyle(.plain)
    }
  }

  private var reactions: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 8) {
        ForEach(interaction.reactions) { reaction in
          Button {
            toggleReaction(reaction.id)
          } label: {
            HStack(spacing: 4) {
              switch reaction.id {
              case .emoji(let value): Text(verbatim: value)
              case .sticker(let id): PlazaStickerIcon(id: id, animated: true).frame(width: 24, height: 24)
              }
              Text(reaction.count.formatted()).monospacedDigit()
            }
            .padding(.horizontal, 8)
            .frame(minHeight: 36)
            .background(reaction.selected ? ShaftTheme.placeholder : .clear, in: Capsule())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(reaction.selected ? "取消表情互动" : "添加表情互动")
          .accessibilityValue(Text(reaction.count.formatted()))
          .accessibilityAddTraits(reaction.selected ? .isSelected : [])
          .disabled(connection.pendingInteractions.contains(item.id))
        }
      }
    }
    .scrollIndicators(.hidden)
  }

  private func toggleReaction(_ key: ShaftPlazaReaction.Key) {
    let alreadySelected = interaction.reactions.contains { $0.id == key && $0.selected }
    performInteraction { try await $0.setReaction(!alreadySelected, post: item.id, reaction: key) }
  }

  private func toggleLike() {
    let desired = !liked
    performInteraction { try await $0.setLiked(desired, post: item.id) }
  }

  private func performInteraction(_ action: @escaping (ShaftPlaza) async throws -> ShaftPlazaPost) {
    guard session.user?.id == owner, connection.revision == scope else { return }
    failure = nil
    Task {
      guard session.user?.id == owner, connection.revision == scope else { return }
      do {
        try await connection.interact(post: item.id, scope: scope, using: action)
      } catch {
        if session.user?.id == owner, connection.revision == scope, !Task.isCancelled {
          failure = error.localizedDescription
        }
      }
    }
  }
}

private struct PlazaAttachmentView: View {
  @Environment(SessionStore.self) private var session
  let connection: PlazaConnection
  let owner: Int64
  let scope: UUID
  let postID: Int64
  let author: Int64
  let image: ShaftPlazaImage
  @State private var preview: CGImage?
  @State private var failure: String?
  @State private var loadID = 0

  var body: some View {
    Group {
      if !active {
        ShaftStatus(title: "广场会话已切换", icon: "person.crop.circle")
      } else if connection.blockedIDs.contains(author) {
        ShaftStatus(title: "已屏蔽此用户", icon: "person.crop.circle.badge.minus")
      } else if connection.deletedIDs.contains(postID) {
        ShaftStatus(title: "帖子已删除", icon: "trash")
      } else if let preview {
        Image(decorative: preview, scale: 1).resizable().scaledToFit().accessibilityLabel("帖子图片")
      } else if let failure {
        ShaftStatus(title: "无法加载图片", icon: "photo", message: failure) { loadID += 1 }
      } else {
        ProgressView("正在加载图片…")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(ShaftTheme.background)
    .navigationTitle("帖子图片")
    .navigationBarTitleDisplayMode(.inline)
    .task(id: loadID) { await load() }
  }

  private var active: Bool { session.user?.id == owner && connection.revision == scope }

  private func load() async {
    guard active, let client = connection.client, !connection.blockedIDs.contains(author),
      !connection.deletedIDs.contains(postID) else { return }
    failure = nil
    do {
      let data: Data
      do {
        data = try await ShaftPlaza.attachment(image)
      } catch let error as ShaftPlaza.Failure
        where error == .invalidRequest || error == .http(401) || error == .http(403)
      {
        guard active else { throw CancellationError() }
        let refreshed = try await client.post(postID)
        guard let attachment = refreshed.images.first(where: { $0.id == image.id }) else { throw error }
        guard active else { throw CancellationError() }
        data = try await ShaftPlaza.attachment(attachment)
      }
      try Task.checkCancellation()
      let options = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: 1_600,
      ] as CFDictionary
      guard let source = CGImageSourceCreateWithData(data as CFData, nil),
        let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options)
      else { throw ShaftPlaza.Failure.incompatibleResponse }
      if active { preview = thumbnail }
    } catch {
      if active, !Task.isCancelled { failure = error.localizedDescription }
    }
  }
}
