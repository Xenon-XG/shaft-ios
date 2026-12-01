import PixShaftCore
import SwiftUI

struct LibraryView: View {
  @Environment(SessionStore.self) private var session
  @Environment(LibraryStore.self) private var library
  @State private var confirmSignOut = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 24) {
        account
        NavigationLink {
          NovelShelfView()
        } label: {
          Label("本地书库", systemImage: "books.vertical")
            .frame(minHeight: 48)
        }
        NavigationLink {
          DownloadsView()
        } label: {
          Label("下载", systemImage: "arrow.down.circle")
            .frame(minHeight: 48)
        }
        NavigationLink {
          BrowsingHistoryView()
        } label: {
          Label("浏览记录", systemImage: "clock.arrow.circlepath")
            .frame(minHeight: 48)
        }
        NavigationLink {
          ReadingStatisticsView()
        } label: {
          Label("阅读统计", systemImage: "chart.bar")
            .frame(minHeight: 48)
        }
        NavigationLink {
          ShaftPlazaView()
        } label: {
          Label("Shaft 广场", systemImage: "bubble.left.and.bubble.right")
            .frame(minHeight: 48)
        }
        NavigationLink {
          PinnedContentView()
        } label: {
          Label("我置顶的内容", systemImage: "pin")
            .frame(minHeight: 48)
        }
        Text("稍后再看")
          .font(ShaftTheme.title(22, relativeTo: .title2))
          .accessibilityAddTraits(.isHeader)
        if library.artworks.isEmpty {
          ShaftStatus(
            title: "还没有保存的作品", icon: "clock",
            message: "长按作品卡片，或在详情页点按「稍后再看」。")
        } else {
          NavigationLink {
            BatchWorkSelectionView(list: BatchWorkList(artworks: library.artworks))
          } label: {
            Label("批量下载", systemImage: "square.and.arrow.down.on.square")
              .frame(minHeight: 48)
          }
          ArtworkGrid(artworks: library.artworks)
        }
      }
      .padding(20)
      .frame(maxWidth: 720, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
    .background(ShaftTheme.background)
    .navigationTitle("我的")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        NavigationLink {
          SettingsView()
        } label: {
          Label("设置", systemImage: "gearshape")
        }
      }
    }
    .confirmationDialog("退出 Pixiv 登录？", isPresented: $confirmSignOut, titleVisibility: .visible) {
      Button("退出登录", role: .destructive) { session.signOut() }
    } message: {
      Text("退出将清除此账号尚未同步的收藏和关注。设备上的「稍后再看」会保留。")
    }
  }

  private var account: some View {
    VStack(alignment: .leading, spacing: 12) {
      Label(accountName, systemImage: "person.crop.circle")
        .font(ShaftTheme.title(19, relativeTo: .headline))
      if !session.accounts.isEmpty {
        NavigationLink {
          AccountsView()
        } label: {
          Label("账号管理", systemImage: "person.2.crop.square.stack")
            .frame(minHeight: 48)
        }
      }
      if let user = session.user {
        NavigationLink {
          BookmarksView(userID: user.id)
        } label: {
          Label("Pixiv 收藏", systemImage: "bookmark")
            .frame(minHeight: 48)
        }
        NavigationLink {
          NovelMarkersView()
        } label: {
          Label("Pixiv 小说书签", systemImage: "bookmark.circle")
            .frame(minHeight: 48)
        }
        NavigationLink {
          WatchlistView()
        } label: {
          Label("追更", systemImage: "bell")
            .frame(minHeight: 48)
        }
        NavigationLink {
          FollowingWorksView()
        } label: {
          Label("关注动态", systemImage: "person.2")
            .frame(minHeight: 48)
        }
        NavigationLink {
          NotificationsView()
        } label: {
          Label("通知与公告", systemImage: "bell.badge")
            .frame(minHeight: 48)
        }
        NavigationLink {
          PendingChangesView()
        } label: {
          Label(
            session.pendingChanges.isEmpty
              ? "收藏与关注同步" : "收藏与关注同步（\(session.pendingChanges.count)）",
            systemImage: "arrow.triangle.2.circlepath"
          )
          .frame(minHeight: 48)
        }
        Button("退出登录", role: .destructive) { confirmSignOut = true }
          .frame(minHeight: 48)
          .disabled(session.signingIn)
      } else if session.signingIn {
        ProgressView("正在登录…")
      } else if session.canSignIn {
        Button("登录 Pixiv") {
          Task { await session.signIn() }
        }
        .buttonStyle(ShaftPrimaryButton())
      } else {
        NavigationLink {
          PixivLoginSettingsView()
        } label: {
          Label("配置 Pixiv 登录", systemImage: "person.crop.circle.badge.plus")
            .frame(minHeight: 48)
        }
      }
      if let error = session.errorMessage {
        Text(error)
          .font(.subheadline)
          .foregroundStyle(.secondary)
      }
    }
    .padding(18)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 22))
  }

  private var accountName: String {
    guard let user = session.user else { return "访客" }
    return user.name.isEmpty ? "Pixiv 账号" : user.name
  }
}

private struct BookmarksView: View {
  @Environment(SessionStore.self) private var session
  let userID: Int64
  @State private var isPrivate = true
  @State private var showsNovels = false
  @State private var tag: String?
  @State private var pickingTag = false

  var body: some View {
    VStack(spacing: 0) {
      if session.user?.id == userID {
        Picker("作品类型", selection: $showsNovels) {
          Text("插画与漫画").tag(false)
          Text("小说").tag(true)
        }
        .pickerStyle(.segmented)
        .frame(minHeight: 48)
        .padding(.horizontal, 20)
        .frame(maxWidth: 720)
        Picker("收藏范围", selection: $isPrivate) {
          Text("私密").tag(true)
          Text("公开").tag(false)
        }
        .pickerStyle(.segmented)
        .frame(minHeight: 48)
        .padding(.horizontal, 20)
        .frame(maxWidth: 720)
        Button {
          pickingTag = true
        } label: {
          Label(tag == "未分類" ? "未分类" : (tag ?? "全部标签"), systemImage: "tag")
            .frame(minHeight: 48)
        }
        if showsNovels {
          NovelFeedView(
            feed: .bookmarks(userID: userID, isPrivate: isPrivate, tag: tag),
            emptyMessage: "这里暂时没有收藏的小说。",
            contentRevision: session.bookmarkRevision)
        } else {
          ArtworkFeedView(
            feed: .bookmarks(userID: userID, isPrivate: isPrivate, tag: tag),
            emptyMessage: "这里暂时没有收藏的作品。",
            contentRevision: session.bookmarkRevision)
        }
      } else {
        ShaftStatus(title: "登录后查看 Pixiv 收藏", icon: "person.crop.circle")
          .frame(maxHeight: .infinity)
      }
    }
    .background(ShaftTheme.background)
    .onChange(of: isPrivate) { _, _ in tag = nil }
    .onChange(of: showsNovels) { _, _ in tag = nil }
    .sheet(isPresented: $pickingTag) {
      BookmarkTagBrowser(
        userID: userID, content: showsNovels ? .novel : .artwork,
        visibility: isPrivate ? .privateOnly : .publicOnly, tag: $tag)
    }
    .navigationTitle("Pixiv 收藏")
  }
}
