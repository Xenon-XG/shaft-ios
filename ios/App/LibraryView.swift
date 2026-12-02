import PixShaftCore
import SwiftUI

struct LibraryView: View {
  @Environment(SessionStore.self) private var session
  @Environment(LibraryStore.self) private var library
  @Environment(DownloadStore.self) private var downloads
  @Environment(NovelLibraryStore.self) private var books
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var confirmSignOut = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        account
        LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 225 : 135), spacing: 10)], spacing: 10) {
          NavigationLink { NovelShelfView() } label: {
            BrowseTile(title: "本地书库", symbol: "books.vertical", count: books.entries.count)
          }
          .accessibilityIdentifier("library.books")
          NavigationLink { DownloadsView() } label: {
            BrowseTile(title: "下载", symbol: "arrow.down.circle", count: downloads.downloads.count)
          }
          .accessibilityIdentifier("library.downloads")
          NavigationLink { BrowsingHistoryView() } label: {
            BrowseTile(title: "浏览记录", symbol: "clock.arrow.circlepath")
          }
          .accessibilityIdentifier("library.history")
          NavigationLink { PinnedContentView() } label: {
            BrowseTile(title: "我置顶的内容", symbol: "pin")
          }
        }
        .buttonStyle(.plain)
        HStack {
          BrowseSectionTitle(title: "稍后再看")
          if !library.artworks.isEmpty {
            NavigationLink {
              BatchWorkSelectionView(list: BatchWorkList(artworks: library.artworks))
            } label: {
              Text("批量下载").font(.subheadline).fixedSize().frame(minHeight: 44)
            }
          }
        }
        if library.artworks.isEmpty {
          Label("长按作品卡片即可存到这里。", systemImage: "clock")
            .font(.subheadline).foregroundStyle(ShaftTheme.muted)
        } else {
          ArtworkGrid(artworks: library.artworks)
        }
        BrowseSectionTitle(title: "更多")
        BrowseLinks {
          NavigationLink { ReadingStatisticsView() } label: {
            BrowseRow(title: "阅读统计", symbol: "chart.bar")
          }
          Divider().padding(.leading, 54)
          NavigationLink { ShaftPlazaView() } label: {
            BrowseRow(title: "Shaft 广场", symbol: "bubble.left.and.bubble.right")
          }
          Divider().padding(.leading, 54)
          NavigationLink { PublicChatView() } label: {
            BrowseRow(title: "公开聊天室", symbol: "text.bubble")
          }
        }
      }
      .padding(20).frame(maxWidth: 720, alignment: .leading).frame(maxWidth: .infinity)
    }
    .background(ShaftTheme.background)
    .navigationTitle("我的")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        NavigationLink { SettingsView() } label: { Label("设置", systemImage: "gearshape") }
      }
    }
    .confirmationDialog("退出 Pixiv 登录？", isPresented: $confirmSignOut, titleVisibility: .visible) {
      Button("退出登录", role: .destructive) { session.signOut() }
    } message: {
      Text("退出将清除此账号尚未同步的收藏和关注。设备上的「稍后再看」会保留。")
    }
  }

  private var account: some View {
    VStack(alignment: .leading, spacing: 10) {
      ViewThatFits(in: .horizontal) {
        HStack { identity; Spacer(minLength: 12); accountAction }
        VStack(alignment: .leading, spacing: 2) { identity; accountAction }
      }
      if let user = session.user {
        DisclosureGroup("账号与关注") {
          VStack(alignment: .leading, spacing: 0) {
            NavigationLink { BookmarksView(userID: user.id) } label: { BrowseRow(title: "Pixiv 收藏", symbol: "bookmark") }
            NavigationLink { NovelMarkersView() } label: { BrowseRow(title: "Pixiv 小说书签", symbol: "bookmark.circle") }
            NavigationLink { WatchlistView() } label: { BrowseRow(title: "追更", symbol: "bell") }
            NavigationLink { FollowingWorksView() } label: { BrowseRow(title: "关注动态", symbol: "person.2") }
            NavigationLink { NotificationsView() } label: { BrowseRow(title: "通知与公告", symbol: "bell.badge") }
            NavigationLink { PendingChangesView() } label: {
              BrowseRow(title: "收藏与关注同步", symbol: "arrow.triangle.2.circlepath",
                        detail: session.pendingChanges.isEmpty ? nil : "待同步 \(session.pendingChanges.count) 项")
            }
            Button("退出登录", role: .destructive) { confirmSignOut = true }
              .frame(minHeight: 44).disabled(session.signingIn)
          }
          .buttonStyle(.plain)
        }
      }
      if let error = session.errorMessage {
        Text(error).font(.subheadline).foregroundStyle(.secondary)
      }
    }
    .padding(14).frame(maxWidth: .infinity, alignment: .leading)
    .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 16))
  }

  private var identity: some View {
    HStack(spacing: 10) {
      Image(systemName: session.user == nil ? "person" : "person.fill")
        .font(.headline).foregroundStyle(.tint)
        .frame(width: 42, height: 42).background(.tint.opacity(0.11), in: Circle())
        .accessibilityHidden(true)
      Text(accountName).font(.headline)
    }
  }

  @ViewBuilder
  private var accountAction: some View {
    if !session.accounts.isEmpty {
      NavigationLink("账号管理") { AccountsView() }.frame(minHeight: 44)
    } else if session.signingIn {
      ProgressView("正在登录…")
    } else if session.canSignIn {
      Button("登录 Pixiv") { Task { await session.signIn() } }.frame(minHeight: 44)
    } else {
      NavigationLink("配置登录") { PixivLoginSettingsView() }.frame(minHeight: 44)
    }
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
