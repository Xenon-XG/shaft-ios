import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

struct ArtistRoute: Hashable {
  let id: Int64
  var name: String?
}

struct ArtistProfileView: View {
  @Environment(SessionStore.self) private var session
  @Environment(HistoryStore.self) private var history
  @Environment(PinnedArtistStore.self) private var pinnedArtists
  let route: ArtistRoute
  @State private var profile: ArtistProfile?
  @State private var error: String?
  @State private var actionError: String?
  @State private var pinError: String?
  @State private var followOverride: Bool?
  @State private var updating = false
  @State private var works: ArtistWorks = .illustrations
  @State private var retry = 0
  @State private var openExtra: Extra?

  private enum Extra: String, Identifiable {
    case mangaSeries, novelSeries, artworkBookmarks, novelBookmarks
    var id: Self { self }
  }

  private enum ArtistWorks: String, CaseIterable {
    case illustrations = "插画"
    case manga = "漫画"
    case novels = "小说"
  }

  private struct LoadKey: Hashable {
    let session: UUID
    let retry: Int
  }

  var body: some View {
    VStack(spacing: 0) {
      if let profile { card(profile) }
      if let error {
        ShaftStatus(
          title: "画师资料加载失败", icon: "person.crop.circle.badge.exclamationmark",
          message: error
        ) { retry += 1 }
      }
      if session.user != nil {
        selector
        workFeed
      } else if profile == nil && error == nil {
        ProgressView("加载画师…").frame(maxHeight: .infinity)
      } else {
        Spacer()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(ShaftTheme.background)
    .navigationTitle(profile?.artist.name ?? route.name ?? "画师")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        if let artist = profile?.artist {
          let isPinned = pinnedArtists.artists.contains { $0.id == artist.id }
          Button {
            do { try pinnedArtists.toggle(artist) } catch { pinError = error.localizedDescription }
          } label: {
            Label(isPinned ? "取消置顶" : "置顶画师", systemImage: isPinned ? "pin.fill" : "pin")
          }
        }
        ShareLink(item: Artist.pixivURL(id: route.id)) {
          Label("分享画师", systemImage: "square.and.arrow.up")
        }
      }
    }
    .alert(
      "关注操作失败",
      isPresented: Binding(
        get: { actionError != nil }, set: { if !$0 { actionError = nil } }
      )
    ) {
      Button("好", role: .cancel) { actionError = nil }
    } message: {
      Text(actionError ?? "")
    }
    .alert("置顶画师", isPresented: Binding(get: { pinError != nil }, set: { if !$0 { pinError = nil } })) {
      Button("好", role: .cancel) { pinError = nil }
    } message: {
      Text(pinError ?? "")
    }
    .task(id: LoadKey(session: session.revision, retry: retry)) { await load() }
    .navigationDestination(item: $openExtra) { extra in
      switch extra {
      case .mangaSeries:
        ArtistSeriesView(query: ArtistSeriesQuery(artistID: route.id, kind: .manga))
      case .novelSeries:
        ArtistSeriesView(query: ArtistSeriesQuery(artistID: route.id, kind: .novel))
      case .artworkBookmarks:
        ArtworkFeedView(
          feed: .bookmarks(userID: route.id, isPrivate: false),
          emptyMessage: "这位画师没有公开收藏的作品。"
        )
        .navigationTitle("公开作品收藏")
      case .novelBookmarks:
        NovelFeedView(
          feed: .bookmarks(userID: route.id, isPrivate: false),
          emptyMessage: "这位画师没有公开收藏的小说。"
        )
        .navigationTitle("公开小说收藏")
      }
    }
  }

  private func card(_ profile: ArtistProfile) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top, spacing: 12) {
        ArtistAvatar(url: profile.artist.avatar, name: profile.artist.name)
        VStack(alignment: .leading, spacing: 4) {
          Text(profile.artist.name).font(ShaftTheme.title(20, relativeTo: .title3))
          if let handle = profile.artist.handle, !handle.isEmpty {
            Text("@\(handle)").font(.subheadline).foregroundStyle(ShaftTheme.muted)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      if !profile.biography.isEmpty {
        Text(profile.biography.plainPixivCaption)
          .font(.subheadline)
          .lineLimit(4)
          .foregroundStyle(ShaftTheme.muted)
          .textSelection(.enabled)
      }
      let counts = [
        profile.illustrations.map { "\($0) 插画" },
        profile.manga.map { "\($0) 漫画" },
        profile.novels.map { "\($0) 小说" },
      ].compactMap { $0 }
      if !counts.isEmpty {
        Text(counts.joined(separator: " · "))
          .font(.footnote)
          .foregroundStyle(ShaftTheme.muted)
      }
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 14) { actions(profile) }
        VStack(alignment: .leading, spacing: 2) { actions(profile) }
      }
    }
    .padding(14)
    .frame(maxWidth: 680, alignment: .leading)
    .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 22))
    .padding(.horizontal, 20)
    .padding(.top, 8)
  }

  @ViewBuilder
  private func actions(_ profile: ArtistProfile) -> some View {
    if let me = session.user?.id, me != route.id {
      let change = session.pendingChange(.artistFollow, targetID: route.id)
      if change?.enabled ?? followOverride ?? profile.artist.isFollowed ?? false {
        Button {
          Task { await setFollowed(false, privately: false) }
        } label: {
          Label("取消关注", systemImage: "person.badge.minus").frame(minHeight: 48)
        }
        .disabled(updating)
      } else {
        Menu {
          Button("公开关注") { Task { await setFollowed(true, privately: false) } }
          Button("私密关注") { Task { await setFollowed(true, privately: true) } }
        } label: {
          Label("关注", systemImage: "person.badge.plus").frame(minHeight: 48)
        }
        .disabled(updating)
      }
      if let change { ChangeIndicator(change: change) }
    }
    if session.user != nil {
      NavigationLink {
        ArtistListScreen(title: "关注的画师", feed: .following(route.id, .publicOnly))
      } label: {
        Text("关注列表").frame(minHeight: 48)
      }
      NavigationLink {
        ArtistListScreen(title: "粉丝", feed: .followers(route.id))
      } label: {
        Text("粉丝").frame(minHeight: 48)
      }
      Menu {
        Button("漫画系列") { openExtra = .mangaSeries }
        Button("小说系列") { openExtra = .novelSeries }
        Button("公开作品收藏") { openExtra = .artworkBookmarks }
        Button("公开小说收藏") { openExtra = .novelBookmarks }
      } label: {
        Label("更多画师内容", systemImage: "ellipsis.circle").frame(minHeight: 48)
      }
    }
    Link(destination: Artist.pixivURL(id: route.id)) {
      Label("在 Pixiv 打开", systemImage: "arrow.up.right").frame(minHeight: 48)
    }
  }

  private var selector: some View {
    Picker("画师作品", selection: $works) {
      ForEach(ArtistWorks.allCases, id: \.self) { kind in
        Text(kind.rawValue).tag(kind)
      }
    }
    .pickerStyle(.segmented)
    .frame(minHeight: 48)
    .padding(.horizontal, 20)
    .frame(maxWidth: 720)
  }

  @ViewBuilder
  private var workFeed: some View {
    switch works {
    case .illustrations:
      ArtworkFeedView(feed: .creator(route.id, .illustration), emptyMessage: "没有可显示的插画。")
    case .manga:
      ArtworkFeedView(feed: .creator(route.id, .manga), emptyMessage: "没有可显示的漫画。")
    case .novels:
      NovelFeedView(feed: .creator(route.id), emptyMessage: "没有可显示的小说。")
    }
  }

  private func load() async {
    error = nil
    followOverride = nil
    profile = nil
    let revision = session.revision
    do {
      let info = try await session.request { access in
        try await session.client.artist(id: route.id, access: access)
      }
      try Task.checkCancellation()
      guard session.revision == revision else { return }
      profile = info
      await history.visit(
        HistoryEntry(
          kind: .artist, targetID: info.artist.id,
          title: info.artist.name, thumbnail: info.artist.avatar))
    } catch {
      if !Task.isCancelled && session.revision == revision {
        self.error = error.localizedDescription
      }
    }
  }

  private func setFollowed(_ enabled: Bool, privately: Bool) async {
    guard !updating else { return }
    updating = true
    defer { updating = false }
    let revision = session.revision
    do {
      try await session.setArtistFollowed(enabled, id: route.id, privately: privately)
      if session.revision == revision { followOverride = enabled }
    } catch {
      if session.revision == revision { actionError = error.localizedDescription }
    }
  }
}

struct ArtistSearchView: View {
  @Environment(SessionStore.self) private var session
  @Environment(SearchLibrary.self) private var history
  @State private var input = ""
  @State private var keyword = ""
  @State private var direct: ArtistRoute?

  var body: some View {
    Group {
      if keyword.isEmpty {
        ShaftStatus(
          title: "搜索画师", icon: "person.crop.circle",
          message: "输入画师名、数字 ID 或 Pixiv 画师链接。")
      } else if session.user == nil {
        ShaftStatus(title: "登录后按名称搜索画师", icon: "person.crop.circle")
      } else {
        ArtistListScreen(title: "搜索画师", feed: .search(keyword))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(ShaftTheme.background)
    .navigationTitle("搜索画师")
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        NavigationLink {
          PinnedArtistsView()
        } label: {
          Label("置顶画师", systemImage: "pin")
        }
        SearchHistoryButton(scope: .artist) { query in
          input = query
          submit(query)
        }
      }
    }
    .searchable(text: $input, prompt: "画师名、ID 或链接")
    .onSubmit(of: .search) {
      submit(input)
    }
    .onChange(of: input) { _, value in
      if value.isEmpty { keyword = "" }
    }
    .navigationDestination(item: $direct) { route in ArtistProfileView(route: route) }
  }

  private func submit(_ query: String) {
    let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
    history.record(value, in: .artist)
    if let id = Artist.id(fromLink: value) ?? Int64(value), id > 0 {
      direct = ArtistRoute(id: id)
    } else {
      keyword = value
    }
  }
}

@MainActor
@Observable
final class PinnedArtistStore {
  private static let key = "pinnedArtists.v1"
  private(set) var artists: [PinnedArtist]

  init() {
    let saved = UserDefaults.standard.data(forKey: Self.key)
    artists = saved.flatMap { try? PinnedArtistsBackup.restore($0, into: []) } ?? []
  }

  func toggle(_ artist: Artist) throws {
    if artists.contains(where: { $0.id == artist.id }) {
      try remove(artist.id)
    } else {
      try merge([PinnedArtist(artist)])
    }
  }

  func remove(_ id: Int64) throws { try save(artists.filter { $0.id != id }) }

  func merge(_ imported: [PinnedArtist]) throws {
    try save(PinnedArtistsBackup.merge(artists, with: imported))
  }

  private func save(_ artists: [PinnedArtist]) throws {
    UserDefaults.standard.set(try PinnedArtistsBackup.export(artists), forKey: Self.key)
    self.artists = artists
  }
}

struct PinnedArtistsView: View {
  @Environment(PinnedArtistStore.self) private var store
  @State private var importing = false
  @State private var importTask: Task<Void, Never>?
  @State private var exporting = false
  @State private var exportFile: BinaryExportFile?
  @State private var failure: String?

  var body: some View {
    List {
      if store.artists.isEmpty {
        ContentUnavailableView(
          "还没有置顶画师", systemImage: "pin",
          description: Text("在画师主页点击图钉即可置顶。"))
      }
      ForEach(store.artists) { artist in
        NavigationLink(value: ArtistRoute(id: artist.id, name: artist.name)) {
          HStack(spacing: 12) {
            ArtistAvatar(url: artist.avatar, name: artist.name)
            Text(artist.name).font(.headline)
          }
          .frame(minHeight: 48)
        }
        .swipeActions(allowsFullSwipe: false) {
          Button("取消置顶", role: .destructive) {
            do { try store.remove(artist.id) } catch { failure = error.localizedDescription }
          }
        }
      }
    }
    .navigationTitle("置顶画师")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button("合并 JSON 备份") { importing = true }
          Button("导出置顶画师") { prepareExport() }.disabled(store.artists.isEmpty)
        } label: {
          if importTask != nil {
            ProgressView().accessibilityLabel("正在导入置顶画师")
          } else {
            Label("置顶备份选项", systemImage: "ellipsis.circle")
          }
        }
        .disabled(importTask != nil)
      }
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
      switch result {
      case .success(let url): mergeBackup(at: url)
      case .failure(let error): failure = error.localizedDescription
      }
    }
    .fileExporter(
      isPresented: $exporting, document: exportFile, contentType: .json,
      defaultFilename: "Shaft-Pinned-Artists"
    ) { result in
      if case .failure(let error) = result { failure = error.localizedDescription }
      exportFile = nil
    }
    .alert("置顶备份失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("好", role: .cancel) { failure = nil }
    } message: {
      Text(failure ?? "")
    }
    .onDisappear { importTask?.cancel() }
  }

  private func prepareExport() {
    do {
      exportFile = BinaryExportFile(data: try PinnedArtistsBackup.export(store.artists))
      exporting = true
    } catch {
      failure = error.localizedDescription
    }
  }

  private func mergeBackup(at url: URL) {
    guard importTask == nil else { return }
    importTask = Task {
      defer { importTask = nil }
      do {
        let imported = try await Task.detached(priority: .utility) {
          let access = url.startAccessingSecurityScopedResource()
          defer { if access { url.stopAccessingSecurityScopedResource() } }
          let data = try Data(contentsOf: url, options: .mappedIfSafe)
          return try PinnedArtistsBackup.restore(data, into: [])
        }.value
        try Task.checkCancellation()
        try store.merge(imported)
      } catch {
        if !Task.isCancelled { failure = error.localizedDescription }
      }
    }
  }
}

struct ArtistListScreen: View {
  @Environment(SessionStore.self) private var session
  let title: String
  let feed: ArtistFeed

  var body: some View {
    PagedFeedView(
      feed: feed, emptyMessage: "这里暂时没有画师。",
      contentRevision: session.followRevision, loadPage: session.client.artists
    ) { artists in
      LazyVStack(spacing: 12) {
        ForEach(artists) { artist in
          NavigationLink(value: ArtistRoute(id: artist.id, name: artist.name)) {
            HStack(spacing: 12) {
              ArtistAvatar(url: artist.avatar, name: artist.name)
              VStack(alignment: .leading, spacing: 4) {
                Text(artist.name).font(.headline)
                if let handle = artist.handle, !handle.isEmpty {
                  Text("@\(handle)").font(.subheadline).foregroundStyle(ShaftTheme.muted)
                }
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              Image(systemName: "chevron.right").foregroundStyle(ShaftTheme.muted)
            }
            .padding(12)
            .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 22))
          }
          .buttonStyle(.plain)
        }
      }
    }
    .navigationTitle(title)
  }
}

struct ArtistAvatar: View {
  let url: URL?
  let name: String

  var body: some View {
    Group {
      if let url {
        PixivImage(url: url, maxPixels: 160, label: name, contentMode: .fill)
      } else {
        Circle().fill(ShaftTheme.placeholder)
          .overlay { Image(systemName: "person.fill").foregroundStyle(ShaftTheme.muted) }
      }
    }
    .frame(width: 46, height: 46)
    .clipShape(Circle())
    .accessibilityHidden(true)
  }
}

struct FollowingWorksView: View {
  @Environment(SessionStore.self) private var session
  @State private var novels = false
  @State private var visibility = WorkVisibility.all

  var body: some View {
    VStack(spacing: 0) {
      if let account = session.user {
        Picker("动态类型", selection: $novels) {
          Text("插画与漫画").tag(false)
          Text("小说").tag(true)
        }
        .pickerStyle(.segmented)
        .frame(minHeight: 48)
        .padding(.horizontal, 20)
        .frame(maxWidth: 720)
        Picker("关注范围", selection: $visibility) {
          Text("全部").tag(WorkVisibility.all)
          Text("公开").tag(WorkVisibility.publicOnly)
          Text("私密").tag(WorkVisibility.privateOnly)
        }
        .pickerStyle(.segmented)
        .frame(minHeight: 48)
        .padding(.horizontal, 20)
        .frame(maxWidth: 720)
        if novels {
          NovelFeedView(
            feed: .following(visibility), emptyMessage: "暂时没有新小说。",
            contentRevision: session.followRevision)
        } else {
          ArtworkFeedView(
            feed: .following(visibility), emptyMessage: "暂时没有新作品。",
            contentRevision: session.followRevision)
        }
        NavigationLink {
          ArtistListScreen(title: "关注的画师", feed: .following(account.id, visibility))
        } label: {
          Label("查看关注的画师", systemImage: "person.2").frame(minHeight: 48)
        }
      } else {
        ShaftStatus(title: "登录后查看关注动态", icon: "person.2.wave.2")
          .frame(maxHeight: .infinity)
      }
    }
    .background(ShaftTheme.background)
    .navigationTitle("关注动态")
  }
}

private struct ArtistSeriesView: View {
  @Environment(SessionStore.self) private var session
  let query: ArtistSeriesQuery

  var body: some View {
    PagedFeedView(
      feed: query, emptyMessage: "这位画师暂时没有系列。", loadPage: session.client.artistSeries
    ) { entries in
      LazyVStack(spacing: 10) {
        ForEach(entries) { entry in
          NavigationLink(
            value: SeriesRoute(kind: query.kind, series: entry.series, creatorID: query.artistID)
          ) {
            HStack(spacing: 14) {
              if let cover = entry.cover {
                PixivImage(url: cover, maxPixels: 144, label: "", contentMode: .fill)
                  .frame(width: 64, height: 64)
                  .clipShape(RoundedRectangle(cornerRadius: 10))
                  .accessibilityHidden(true)
              }
              VStack(alignment: .leading, spacing: 4) {
                Text(entry.series.title).font(.headline)
                if let count = entry.count {
                  Text("\(count) 篇").font(.footnote).foregroundStyle(.secondary)
                }
              }
              Spacer()
            }
            .padding(12)
            .frame(minHeight: 58)
            .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 18))
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
    }
    .navigationTitle(query.kind == .manga ? "漫画系列" : "小说系列")
  }
}
