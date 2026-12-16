import PixShaftCore
import SwiftUI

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
    case mangaSeries, novelSeries, artworkBookmarks, novelBookmarks, relatedArtists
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
      case .relatedArtists:
        ArtistListScreen(title: "相关画师", feed: .related(route.id))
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
        Button("相关画师") { openExtra = .relatedArtists }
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
          title: info.artist.name, thumbnail: info.artist.avatar), accountID: session.user?.id)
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
  @State private var searchPresented = false
  @State private var invalidLink = false
  @State private var initialQuery: String?

  init(query: String? = nil) {
    _initialQuery = State(initialValue: query)
  }

  var body: some View {
    Group {
      if keyword.isEmpty {
        ShaftStatus(
          title: "搜索画师", icon: "person.crop.circle",
          message: "输入画师名、数字 ID 或 Pixiv 画师链接。")
      } else if session.user == nil {
        ShaftSignInPrompt(title: "登录后按名称搜索画师", icon: "person.crop.circle")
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
          PinnedContentView(initialCategory: .artists)
        } label: {
          Label("置顶画师", systemImage: "pin")
        }
        SearchHistoryButton(scope: .artist, select: restore)
      }
    }
    .modifier(PixivSearchBar(
      text: $input, searchPresented: $searchPresented, prompt: "画师名、画师 ID 或链接", submit: submit,
      recentQueries: history.entries(in: .artist).filter {
        if case .query = PixivSearchInput($0.text) { !$0.pinned } else { false }
      }.map(\.text), selectRecent: restore, suggestsTags: false))
    .onChange(of: input) { _, value in
      if value.isEmpty { keyword = "" }
    }
    .onAppear {
      if let query = initialQuery {
        initialQuery = nil
        input = query
        submit(query)
      }
    }
    .navigationDestination(item: $direct) { route in ArtistProfileView(route: route) }
    .alert("无法识别画师链接", isPresented: $invalidLink) {
      Button("好", role: .cancel) {}
    } message: {
      Text("请使用 Pixiv 画师链接，或输入画师 ID。")
    }
  }

  private func restore(_ query: String) {
    searchPresented = false
    input = query
    submit(query)
  }

  private func submit(_ query: String) {
    switch PixivSearchInput(query) {
    case .empty: return
    case .id(let id), .work(.artist(let id)): direct = ArtistRoute(id: id)
    case .invalidLink, .work: invalidLink = true
    case .query(let value):
      history.record(value, in: .artist)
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

  func clear() throws { try save([]) }

  func merge(_ imported: [PinnedArtist]) throws {
    try save(PinnedArtistsBackup.merge(artists, with: imported))
  }

  private func save(_ artists: [PinnedArtist]) throws {
    UserDefaults.standard.set(try PinnedArtistsBackup.export(artists), forKey: Self.key)
    self.artists = artists
  }
}

struct ArtistListScreen: View {
  @Environment(SessionStore.self) private var session
  let title: String
  let feed: ArtistFeed

  private var contentRevision: Int {
    switch feed {
    case .recommended, .related: 0
    default: session.followRevision
    }
  }

  var body: some View {
    PagedFeedView(
      feed: feed, emptyMessage: "这里暂时没有画师。",
      contentRevision: contentRevision, loadPage: session.client.artists
    ) { artists in
      LazyVStack(spacing: 12) {
        ForEach(artists) { artist in
          ArtistFeedCard(artist: artist)
        }
      }
    }
    .navigationTitle(title)
  }
}

private struct ArtistFeedCard: View {
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  let artist: Artist
  @State private var followOverride: Bool?
  @State private var updating = false
  @State private var failure: String?

  private var pending: PendingChange? { session.pendingChange(.artistFollow, targetID: artist.id) }

  private var previews: [ArtistWorkPreview] {
    let filter = preferences.filter
    return Array(artist.workPreviews.lazy.filter { item in
      switch item {
      case .artwork(let work): filter.allows(work)
      case .novel(let work): filter.allows(work)
      }
    }.prefix(3))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(spacing: 12) {
        NavigationLink(value: ArtistRoute(id: artist.id, name: artist.name)) {
          HStack(spacing: 12) {
            ArtistAvatar(url: artist.avatar, name: artist.name)
            VStack(alignment: .leading, spacing: 4) {
              Text(artist.name).font(.headline)
              if let handle = artist.handle, !handle.isEmpty {
                Text("@" + handle).font(.subheadline).foregroundStyle(ShaftTheme.muted)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        if let account = session.user, account.id != artist.id {
          followAction
        }
      }
      let works = previews
      if !works.isEmpty {
        HStack(spacing: 8) {
          ForEach(works.indices, id: \.self) { index in
            preview(works[index])
          }
          ForEach(works.count..<3, id: \.self) { _ in
            Color.clear.aspectRatio(1, contentMode: .fit).accessibilityHidden(true)
          }
        }
        .buttonStyle(.plain)
      }
    }
    .padding(12)
    .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 22))
    .onChange(of: artist.isFollowed) { _, _ in followOverride = nil }
    .onChange(of: session.revision) { _, _ in followOverride = nil }
    .alert("关注操作失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("好", role: .cancel) { failure = nil }
    } message: { Text(failure ?? "") }
  }

  private var followAction: some View {
    let followed = pending?.enabled ?? followOverride ?? artist.isFollowed ?? false
    return HStack(spacing: 4) {
      if let pending { ChangeIndicator(change: pending) }
      Menu {
        if followed {
          Button("取消关注", role: .destructive) { updateFollow(false, privately: false) }
        } else {
          Button("公开关注") { updateFollow(true, privately: false) }
          Button("私密关注") { updateFollow(true, privately: true) }
        }
      } label: {
        Label(followed ? "已关注" : "关注", systemImage: followed ? "person.fill.checkmark" : "person.badge.plus")
          .labelStyle(.iconOnly)
          .frame(minWidth: 44, minHeight: 44)
      }
      .disabled(updating)
    }
  }

  @ViewBuilder private func preview(_ item: ArtistWorkPreview) -> some View {
    switch item {
    case .artwork(let work):
      NavigationLink(value: ArtworkRoute.artwork(work)) {
        cover(work.thumbnail, title: work.title)
      }
    case .novel(let work):
      NavigationLink(value: NovelRoute.detail(work)) {
        cover(work.cover, title: work.title)
      }
    }
  }

  private func cover(_ url: URL?, title: String) -> some View {
    ShaftTheme.placeholder.aspectRatio(1, contentMode: .fit)
      .overlay {
        if let url {
          PixivImage(url: url, maxPixels: 256, label: "", contentMode: .fill)
            .accessibilityHidden(true)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 9))
      .accessibilityLabel(title)
  }

  private func updateFollow(_ enabled: Bool, privately: Bool) {
    guard !updating, let account = session.user, account.id != artist.id else { return }
    let scope = session.revision
    updating = true
    Task {
      defer { updating = false }
      guard session.revision == scope else { return }
      do {
        try await session.setArtistFollowed(enabled, id: artist.id, privately: privately)
        if session.revision == scope { followOverride = enabled }
      } catch {
        if session.revision == scope { failure = error.localizedDescription }
      }
    }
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
        ShaftSignInPrompt(title: "登录后查看关注动态", icon: "person.2.wave.2")
          .frame(maxHeight: .infinity)
      }
    }
    .background(ShaftTheme.background)
    .navigationTitle("关注动态")
    .toolbar {
      if session.user != nil {
        ToolbarItem(placement: .topBarTrailing) {
          NavigationLink {
            ArtistListScreen(title: "推荐画师", feed: .recommended)
          } label: {
            Label("推荐画师", systemImage: "person.2")
          }
        }
      }
    }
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
