import PixShaftCore
import SwiftUI

private enum PersonalRoute: Hashable { case savedWorks }

struct LibraryView: View {
  @Environment(WebDAVAutomaticBackup.self) private var backups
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
        MigrationLink(prominent: true)
        LazyVGrid(columns: [GridItem(.adaptive(minimum: typeSize.isAccessibilitySize ? 225 : 135), spacing: 10)], spacing: 10) {
          NavigationLink(value: NovelRoute.shelf) {
            BrowseTile(title: "本地书库", symbol: "books.vertical", count: books.entries.count)
          }
          .accessibilityIdentifier("library.books")
          NavigationLink { DownloadsView() } label: {
            BrowseTile(title: "下载", symbol: "arrow.down.circle", count: downloads.downloads.count)
          }
          .accessibilityIdentifier("library.downloads")
          NavigationLink(value: PersonalRoute.savedWorks) {
            BrowseTile(title: "稍后再看", symbol: "clock", count: library.artworks.count)
          }
          .accessibilityIdentifier("library.savedWorks")
          NavigationLink { BrowsingHistoryView() } label: {
            BrowseTile(title: "浏览记录", symbol: "clock.arrow.circlepath")
          }
          .accessibilityIdentifier("library.history")
          NavigationLink { PinnedContentView() } label: {
            BrowseTile(title: "我置顶的内容", symbol: "pin")
          }
          NavigationLink { ReadingStatisticsView() } label: {
            BrowseTile(title: "阅读统计", symbol: "chart.bar")
          }
        }
        .buttonStyle(.plain)
        BrowseSectionTitle(title: "社区")
        BrowseLinks {
          NavigationLink { ShaftPlazaView() } label: {
            BrowseRow(title: "Shaft 广场", symbol: "bubble.left.and.bubble.right")
          }
          Divider().padding(.leading, 54)
          NavigationLink { PublicChatView() } label: {
            BrowseRow(title: "公开聊天室", symbol: "text.bubble")
          }
        }
        if !backups.savedCollections.isEmpty {
          NavigationLink { ShaftSavedCollectionsView() } label: {
            BrowseRow(title: "Shaft 精华", symbol: "rectangle.stack",
                      detail: "\(backups.savedCollections.count) 份已导入")
          }
          .buttonStyle(.plain)
          .accessibilityIdentifier("library.savedCollections")
        }
      }
      .padding(20).frame(maxWidth: 720, alignment: .leading).frame(maxWidth: .infinity)
    }
    .background(ShaftTheme.background)
    .navigationTitle("我的")
    .task { try? backups.loadCollections() }
    .navigationDestination(for: PersonalRoute.self) { _ in SavedWorksView() }
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        NavigationLink { SettingsView() } label: { Label("设置", systemImage: "gearshape") }
          .accessibilityIdentifier("library.settings")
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
      accountAction.accessibilityIdentifier("library.account")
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
            Button("退出登录", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { confirmSignOut = true }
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
    .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(ShaftTheme.border).allowsHitTesting(false) }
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
    if session.signingIn {
      VStack(alignment: .leading) { identity; ProgressView("正在登录…") }
    } else {
      NavigationLink {
        AccountsView()
      } label: {
        accountLabel(action: session.accounts.isEmpty ? "登录 Pixiv" : "账号管理")
      }
        .buttonStyle(.plain)
    }
  }

  private func accountLabel(action: String) -> some View {
    ViewThatFits(in: .horizontal) {
      HStack {
        identity.fixedSize(horizontal: true, vertical: false)
        Spacer(minLength: 12)
        accountLinkTitle(action)
      }
      VStack(alignment: .leading, spacing: 6) { identity; accountLinkTitle(action) }
    }
    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("\(accountName)，\(action)")
  }

  private func accountLinkTitle(_ title: String) -> some View {
    HStack(spacing: 5) {
      Text(title).font(.subheadline.weight(.semibold))
      Image(systemName: "chevron.right").font(.caption.bold()).accessibilityHidden(true)
    }
    .foregroundStyle(.tint)
  }

  private var accountName: String {
    guard let user = session.user else { return "访客" }
    return user.name.isEmpty ? "Pixiv 账号" : user.name
  }
}

private struct ShaftSavedCollectionsView: View {
  @Environment(WebDAVAutomaticBackup.self) private var backups
  @State private var failure: String?

  var body: some View {
    List {
      ForEach(backups.savedCollections) { collection in
        NavigationLink {
          collectionDetail(collection)
        } label: {
          BrowseRow(title: collection.title, symbol: "rectangle.stack", detail: collection.category)
        }
        .swipeActions(allowsFullSwipe: false) {
          Button("移除", systemImage: "trash", role: .destructive) {
            do { try backups.replaceCollections(backups.savedCollections.filter { $0.id != collection.id }) }
            catch { failure = "无法更新本机的 Shaft 精华。" }
          }
        }
      }
      if let failure { Text(failure).foregroundStyle(.secondary) }
    }
    .navigationTitle("Shaft 精华")
  }

  private func collectionDetail(_ collection: ShaftSavedCollection) -> some View {
    List {
      if let id = collection.seriesID {
        NavigationLink(value: SeriesRoute(kind: .manga, series: WorkSeries(id: id, title: collection.title),
                                          creatorID: collection.creatorID)) {
          Label("查看漫画系列", systemImage: "books.vertical")
        }
      }
      if let id = collection.creatorID {
        NavigationLink(value: ArtistRoute(id: id)) { Label("打开画师", systemImage: "person.crop.circle") }
      }
      if let id = collection.artworkID {
        NavigationLink(value: ArtworkRoute.id(id)) { Label("打开原作品", systemImage: "photo") }
      }
      ForEach(collection.works) { work in
        NavigationLink(value: ArtworkRoute.id(work.id)) {
          HStack {
            PixivImage(url: work.thumbnail, maxPixels: 128, label: "", contentMode: .fill)
              .frame(width: 52, height: 52)
              .clipShape(RoundedRectangle(cornerRadius: 7))
              .accessibilityHidden(true)
            Text(work.title)
          }
        }
      }
    }
    .navigationTitle(collection.title)
    .navigationBarTitleDisplayMode(.inline)
  }
}

private struct SavedWorksView: View {
  @Environment(LibraryStore.self) private var library

  var body: some View {
    ScrollView {
      if library.artworks.isEmpty {
        ContentUnavailableView("还没有稍后再看的作品", systemImage: "clock",
                               description: Text("长按作品卡片，选择「稍后再看」。"))
      } else {
        ArtworkGrid(artworks: library.artworks)
          .padding(.horizontal, 20).padding(.vertical, 12)
          .frame(maxWidth: 720).frame(maxWidth: .infinity)
      }
    }
    .background(ShaftTheme.background)
    .navigationTitle("稍后再看")
    .toolbar {
      if !library.artworks.isEmpty {
        ToolbarItemGroup(placement: .topBarTrailing) {
          GalleryOptionsButton()
          NavigationLink {
            BatchWorkSelectionView(list: BatchWorkList(artworks: library.artworks))
          } label: { Label("批量下载", systemImage: "square.and.arrow.down.on.square") }
          .accessibilityIdentifier("saved.batch")
        }
      }
    }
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
