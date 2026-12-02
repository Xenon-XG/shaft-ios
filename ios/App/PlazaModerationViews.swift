import PixShaftCore
import SwiftUI

struct PlazaReportView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(SessionStore.self) private var session
  let connection: PlazaConnection
  let owner: Int64
  let scope: UUID
  let postID: Int64
  @State private var target = ShaftPlazaReportTarget.post
  @State private var reason: ShaftPlazaReportReason?
  @State private var details = ""
  @State private var submitting = false
  @State private var attachments = PlazaAttachmentDraft(limit: 3)
  @State private var submission: Task<Void, Never>?
  @State private var receipt: ShaftPlazaReportReceipt?
  @State private var failure: String?

  private var active: Bool { session.user?.id == owner && connection.revision == scope }

  var body: some View {
    NavigationStack {
      Group {
        if !active {
          ShaftStatus(title: "广场会话已切换", icon: "person.crop.circle")
        } else if let receipt {
          ShaftStatus(
            title: receipt.duplicate ? "此举报已提交" : "举报已提交", icon: "checkmark.circle",
            message: "受理编号 \(receipt.id)")
        } else {
          Form {
            Picker("举报对象", selection: $target) {
              Text("帖子").tag(ShaftPlazaReportTarget.post)
              Text("用户").tag(ShaftPlazaReportTarget.user)
            }
            Picker("原因", selection: $reason) {
              Text("请选择").tag(nil as ShaftPlazaReportReason?)
              ForEach(ShaftPlazaReportReason.allCases) { item in
                Text(title(for: item)).tag(Optional(item))
              }
            }
            TextField("补充说明", text: $details, axis: .vertical).lineLimit(3...6)
            PlazaAttachmentPicker(draft: attachments)
            Button("提交举报") { submit() }.disabled(reason == nil || attachments.processing)
            if submitting && attachments.uploadIndex == nil { ProgressView("正在提交举报…") }
            if let failure { Text(failure).foregroundStyle(.secondary) }
          }
          .disabled(submitting)
        }
      }
      .navigationTitle("举报")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button(receipt == nil ? "关闭" : "完成") { dismiss() }.disabled(submitting)
        }
      }
    }
    .interactiveDismissDisabled(submitting)
    .onChange(of: active) { _, value in if !value { submission?.cancel() } }
    .onDisappear { submission?.cancel() }
  }

  private func title(for reason: ShaftPlazaReportReason) -> String {
    switch reason {
    case .childSafety: "未成年人安全"
    case .sexual: "色情内容"
    case .violence: "暴力内容"
    case .hate: "仇恨言论"
    case .harassment: "骚扰"
    case .privacy: "侵犯隐私"
    case .advertising: "广告"
    case .spam: "垃圾信息"
    case .illegal: "违法内容"
    case .other: "其他"
    }
  }

  private func submit() {
    guard !submitting, !attachments.processing, receipt == nil, let reason, active,
      let client = connection.client else { return }
    let target = target
    let details = details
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
        let result = try await client.report(
          post: postID, target: target, reason: reason, details: details, attachments: media)
        if active { receipt = result }
      } catch {
        if active, !Task.isCancelled { failure = error.localizedDescription }
      }
    }
  }
}

struct PlazaBlockedUsersView: View {
  @Environment(SessionStore.self) private var session
  let connection: PlazaConnection
  let owner: Int64
  let scope: UUID
  @State private var users: [ShaftPlazaBlockedUser] = []
  @State private var loading = true
  @State private var failure: String?

  private var active: Bool { session.user?.id == owner && connection.revision == scope }

  var body: some View {
    Group {
      if !active {
        ShaftStatus(title: "广场会话已切换", icon: "person.crop.circle")
      } else if loading && users.isEmpty {
        ProgressView("加载已屏蔽的用户…")
      } else {
        List {
          if let failure {
            ShaftStatus(title: "操作失败", icon: "wifi.exclamationmark", message: failure) {
              Task { await load() }
            }
          } else if users.isEmpty {
            Text("没有已屏蔽的用户").foregroundStyle(.secondary)
          }
          ForEach(users) { user in
            HStack {
              Text(verbatim: user.displayName.isEmpty ? "Pixiv \(user.uid)" : user.displayName)
              Spacer()
              Button("解除屏蔽") { unblock(user) }
                .buttonStyle(.borderless)
                .disabled(loading || connection.updatingBlocks)
            }
          }
        }
        .refreshable { await load() }
      }
    }
    .navigationTitle("已屏蔽的用户")
    .navigationBarTitleDisplayMode(.inline)
    .task { await load() }
  }

  private func load() async {
    guard active, !connection.updatingBlocks else { return }
    loading = true
    failure = nil
    defer { loading = false }
    do {
      let result = try await connection.blockedUsers(scope: scope)
      if active { users = result }
    } catch {
      if active, !(error is CancellationError), !Task.isCancelled { failure = error.localizedDescription }
    }
  }

  private func unblock(_ user: ShaftPlazaBlockedUser) {
    Task {
      guard active else { return }
      failure = nil
      do {
        try await connection.setBlocked(false, id: user.uid, scope: scope)
        if active { users.removeAll { $0.uid == user.uid } }
      } catch {
        if active, !(error is CancellationError) { failure = error.localizedDescription }
      }
    }
  }
}
