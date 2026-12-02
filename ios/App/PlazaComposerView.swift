import PixShaftCore
import SwiftUI

struct PlazaComposerView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(SessionStore.self) private var session
  let connection: PlazaConnection
  let owner: Int64
  let scope: UUID
  let replyTo: Int64?
  @State private var title = ""
  @State private var text = ""
  @State private var referenceKind = ShaftPlazaReferenceKind.illustration
  @State private var referenceID = ""
  @State private var requestID = UUID()
  @State private var submitting = false
  @State private var attachments = PlazaAttachmentDraft(limit: 9)
  @State private var submission: Task<Void, Never>?
  @State private var cachedArtwork: Artwork?
  @State private var showingPolicy = false
  @State private var confirmingDiscard = false
  @State private var failure: String?

  init(connection: PlazaConnection, owner: Int64, scope: UUID, replyTo: Int64?, artwork: Artwork? = nil) {
    self.connection = connection
    self.owner = owner
    self.scope = scope
    self.replyTo = replyTo
    if let artwork {
      _referenceKind = State(initialValue: artwork.kind == .manga ? .manga : .illustration)
      _referenceID = State(initialValue: String(artwork.id))
      _cachedArtwork = State(initialValue: artwork.pages.isEmpty ? nil : artwork)
    }
  }

  private var active: Bool { session.user?.id == owner && connection.revision == scope }
  private var policyKey: String { "shaftPlazaPolicy.v1.\(owner).\(connection.address)" }
  private var hasChanges: Bool { !title.isEmpty || !text.isEmpty || !referenceID.isEmpty || !attachments.items.isEmpty }
  private var action: String { replyTo == nil ? "发布" : "发送回复" }
  private var screenTitle: String { replyTo == nil ? "发布帖子" : "回复帖子" }

  private var draft: ShaftPlazaDraft {
    let id = Int64(referenceID.trimmingCharacters(in: .whitespacesAndNewlines))
    return ShaftPlazaDraft(
      requestID: requestID, title: title, text: text, replyTo: replyTo,
      reference: id.map { .init(kind: referenceKind, id: $0) })
  }

  private var canSubmit: Bool {
    active && !submitting && !attachments.processing
      && (referenceID.isEmpty || draft.reference != nil)
      && draft.isValid(hasAttachments: !attachments.items.isEmpty)
  }

  var body: some View {
    NavigationStack {
      Group {
        if active {
          editor
        } else {
          ShaftStatus(title: "广场会话已切换", icon: "person.crop.circle")
        }
      }
      .navigationTitle(screenTitle)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭") {
            if hasChanges && active { confirmingDiscard = true } else { dismiss() }
          }
          .disabled(submitting)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(action) { checkPolicy() }.disabled(!canSubmit)
        }
      }
      .confirmationDialog("丢弃此草稿？", isPresented: $confirmingDiscard, titleVisibility: .visible) {
        Button("丢弃", role: .destructive) { dismiss() }
      }
    }
    .interactiveDismissDisabled(active && (hasChanges || submitting))
    .sheet(isPresented: $showingPolicy) {
      policy
    }
    .onChange(of: title) { _, _ in requestID = UUID() }
    .onChange(of: text) { _, _ in requestID = UUID() }
    .onChange(of: referenceKind) { _, _ in requestID = UUID() }
    .onChange(of: referenceID) { _, _ in requestID = UUID() }
    .onChange(of: attachments.items.map(\.id)) { _, _ in requestID = UUID() }
    .onChange(of: active) { _, value in if !value { submission?.cancel() } }
    .onDisappear { submission?.cancel() }
  }

  private var editor: some View {
    Form {
      Section {
        if replyTo == nil { TextField("标题", text: $title) }
        TextField(replyTo == nil ? "正文" : "回复内容", text: $text, axis: .vertical)
          .lineLimit(5...12)
      } footer: {
        if title.unicodeScalars.count > 120 || text.unicodeScalars.count > 2_000 {
          Text("标题最多 120 字，正文最多 2,000 字。")
        }
      }
      if replyTo == nil {
        Section("关联 Pixiv 内容") {
          Picker("类型", selection: $referenceKind) {
            Text("插画").tag(ShaftPlazaReferenceKind.illustration)
            Text("漫画").tag(ShaftPlazaReferenceKind.manga)
            Text("小说").tag(ShaftPlazaReferenceKind.novel)
            Text("画师").tag(ShaftPlazaReferenceKind.artist)
          }
          TextField("ID（可选）", text: $referenceID).keyboardType(.numberPad)
        }
      }
      PlazaAttachmentPicker(draft: attachments)
      if submitting && attachments.uploadIndex == nil { ProgressView("正在发布…") }
      if let failure { Text(failure).foregroundStyle(.secondary) }
    }
    .disabled(submitting)
  }

  private var policy: some View {
    NavigationStack {
      Form {
        Text("帖子和评论公开可见。禁止发布色情内容、儿童性虐待或剥削内容、暴力或威胁、仇恨、骚扰、未经同意的隐私信息、诈骗、垃圾广告及违法内容。请仅发布你有权分享的内容。")
        Text("你可以在更多菜单中举报帖子、评论和作者，也可屏蔽用户。审核人员可下架违规内容或禁止账号使用广场。举报信息不向作者公开，由审核人员处理。点击「同意并发布」即表示接受本规范（\(ShaftPlaza.policyVersion)）。")
      }
      .navigationTitle("广场发布规范")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { showingPolicy = false }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("同意并发布") {
            guard canSubmit else { return }
            UserDefaults.standard.set(ShaftPlaza.policyVersion, forKey: policyKey)
            showingPolicy = false
            submit()
          }
          .disabled(!canSubmit)
        }
      }
    }
  }

  private func checkPolicy() {
    guard canSubmit else { return }
    if UserDefaults.standard.string(forKey: policyKey) == ShaftPlaza.policyVersion {
      submit()
    } else {
      showingPolicy = true
    }
  }

  private func submit() {
    guard canSubmit, let user = session.user, let client = connection.client,
      UserDefaults.standard.string(forKey: policyKey) == ShaftPlaza.policyVersion else { return }
    let draft = draft
    let name = user.name.isEmpty ? "Pixiv \(user.id)" : user.name
    submitting = true
    failure = nil
    submission = Task {
      defer {
        submitting = false
        submission = nil
      }
      guard active else { return }
      do {
        let media = try await attachments.upload(using: client, isCurrent: { active })
        guard active else { throw CancellationError() }
        let preview = await linkedArtwork(for: draft.reference, hasMedia: !media.isEmpty)
        try Task.checkCancellation()
        guard active else { throw CancellationError() }
        try await connection.publish(
          draft, name: name, policy: ShaftPlaza.policyVersion, scope: scope,
          attachments: media, linkedArtwork: preview)
        if active { dismiss() }
      } catch {
        if active, !Task.isCancelled { failure = error.localizedDescription }
      }
    }
  }
  private func linkedArtwork(for reference: ShaftPlazaDraft.Reference?, hasMedia: Bool) async -> Artwork? {
    guard !hasMedia, let reference, reference.kind == .illustration || reference.kind == .manga
    else { return nil }
    if let cachedArtwork, cachedArtwork.id == reference.id { return cachedArtwork }
    do {
      let artwork = try await session.request { access in
        try await session.client.artwork(id: reference.id, access: access)
      }
      guard active else { return nil }
      cachedArtwork = artwork
      return artwork
    } catch {
      return nil
    }
  }

}
