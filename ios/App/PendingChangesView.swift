import PixShaftCore
import SwiftUI

struct PendingChangesView: View {
  @Environment(SessionStore.self) private var session

  var body: some View {
    List {
      if let error = session.syncError {
        Section {
          Label(error, systemImage: "wifi.exclamationmark")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
      }
      if session.pendingChanges.isEmpty {
        ContentUnavailableView("没有待同步的操作", systemImage: "checkmark.icloud")
      } else {
        ForEach(session.pendingChanges) { change in
          VStack(alignment: .leading, spacing: 8) {
            Text(title(for: change))
              .font(.headline)
            Text("ID \(String(change.targetID))")
              .font(.caption)
              .foregroundStyle(.secondary)
            if let failure = change.failure {
              Text(failure)
                .font(.footnote)
                .foregroundStyle(.secondary)
              Button("重试") { Task { await session.retryChange(change) } }
                .buttonStyle(.borderless)
            } else {
              Label("等待同步", systemImage: "clock")
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
          }
          .padding(.vertical, 4)
        }
      }
    }
    .navigationTitle("收藏与关注同步")
    .task { session.startChangeSync() }
  }

  private func title(for change: PendingChange) -> String {
    switch change.kind {
    case .artworkBookmark: change.enabled ? "收藏作品" : "取消收藏作品"
    case .novelBookmark: change.enabled ? "收藏小说" : "取消收藏小说"
    case .artistFollow: change.enabled ? "关注画师" : "取消关注画师"
    }
  }
}

struct ChangeIndicator: View {
  let change: PendingChange

  var body: some View {
    Label(
      change.failure == nil ? "等待同步" : "同步失败",
      systemImage: change.failure == nil ? "clock" : "exclamationmark.icloud"
    )
    .font(.footnote)
    .foregroundStyle(.secondary)
  }
}
