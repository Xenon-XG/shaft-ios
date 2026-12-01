import PixShaftCore
import SwiftUI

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
