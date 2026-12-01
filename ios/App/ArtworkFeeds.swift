import PixShaftCore
import SwiftUI

struct DiscoverView: View {
  @Environment(SessionStore.self) private var session
  @State private var section = DiscoverSection.recommendations

  private enum DiscoverSection: String, CaseIterable {
    case recommendations = "推荐"
    case latestArt = "最新插画"
    case latestManga = "最新漫画"
    case shaft = "Shaft"

    var feed: ArtworkFeed? {
      switch self {
      case .recommendations: .recommendations
      case .latestArt: .latest(.illustration)
      case .latestManga: .latest(.manga)
      case .shaft: nil
      }
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      Picker("发现分类", selection: $section) {
        ForEach(DiscoverSection.allCases, id: \.self) { section in
          Text(section.rawValue).tag(section)
        }
      }
      .pickerStyle(.segmented)
      .frame(minHeight: 48)
      .padding(.horizontal, 20)
      .frame(maxWidth: 720)
      if let feed = section.feed {
        if session.user == nil && section != .recommendations {
          ShaftStatus(title: "登录后浏览最新投稿", icon: "person.crop.circle")
            .frame(maxHeight: .infinity)
        } else {
          ArtworkFeedView(feed: feed, emptyMessage: "暂时没有作品。")
        }
      } else {
        ShaftDiscoveryView()
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(ShaftTheme.background)
    .navigationTitle("发现")
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        NavigationLink {
          DiscoveryViews()
        } label: {
          Label("热门与特辑", systemImage: "sparkle.magnifyingglass")
        }
        NavigationLink {
          FollowingWorksView()
        } label: {
          Label("关注动态", systemImage: "person.2")
        }
      }
    }
  }
}

struct RankingsView: View {
  @State private var mode = Ranking.daily
  @State private var category = ArtworkCategory.illustration
  @State private var day: Date?

  var body: some View {
    VStack(spacing: 0) {
      Picker("排行类别", selection: $category) {
        Text("插画").tag(ArtworkCategory.illustration)
        Text("漫画").tag(ArtworkCategory.manga)
      }
      .pickerStyle(.segmented)
      .frame(minHeight: 48)
      .padding(.horizontal, 20)
      .frame(maxWidth: 720)
      RankingControls(mode: $mode, date: $day)
      ArtworkFeedView(
        feed: .ranking(mode, category: category, date: day.map(rankingDay)),
        emptyMessage: "这个榜单暂时没有作品。")
    }
    .background(ShaftTheme.background)
    .navigationTitle("排行榜")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        NavigationLink {
          ShaftChartsView()
        } label: {
          Label("Shaft 扩展榜单", systemImage: "chart.bar")
        }
      }
    }
  }
}

struct RankingControls: View {
  @Binding var mode: Ranking
  @Binding var date: Date?
  @State private var choosingDate = false

  var body: some View {
    VStack(spacing: 0) {
      Picker("排行周期", selection: $mode) {
        Text("日榜").tag(Ranking.daily)
        Text("周榜").tag(Ranking.weekly)
        Text("月榜").tag(Ranking.monthly)
      }
      .pickerStyle(.segmented)
      .frame(minHeight: 48)
      HStack {
        Button {
          choosingDate = true
        } label: {
          Label(
            date?.formatted(date: .abbreviated, time: .omitted) ?? "选择日期", systemImage: "calendar"
          )
          .frame(minHeight: 48)
        }
        Spacer()
        if date != nil {
          Button("回到最新") { date = nil }
            .frame(minHeight: 48)
        }
      }
    }
    .padding(.horizontal, 20)
    .frame(maxWidth: 720)
    .sheet(isPresented: $choosingDate) {
      NavigationStack {
        DatePicker(
          "榜单日期",
          selection: Binding(
            get: { date ?? Date() }, set: { date = $0 }
          ), in: ...Date(), displayedComponents: .date
        )
        .datePickerStyle(.graphical)
        .padding(20)
        .navigationTitle("选择榜单日期")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { Button("完成") { choosingDate = false } }
      }
      .presentationDetents([.medium, .large])
    }
  }
}

func rankingDay(_ date: Date) -> String {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = .current
  let components = calendar.dateComponents([.year, .month, .day], from: date)
  return String(
    format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0,
    components.day ?? 0)
}

struct SearchView: View {
  @Environment(SearchLibrary.self) private var history
  @State private var text = ""
  @State private var keyword = ""
  @State private var searchPresented = false
  @State private var options = SearchOptions()
  @State private var route: ArtworkRoute?
  @State private var artistRoute: ArtistRoute?
  @State private var novelID: Int64?
  @State private var initialQuery: String?

  init(query: String? = nil) {
    _initialQuery = State(initialValue: query)
  }

  var body: some View {
    Group {
      if keyword.isEmpty {
        ShaftStatus(
          title: "搜索作品", icon: "magnifyingglass",
          message: "输入标签、关键词、作品 ID 或 Pixiv 作品链接。"
        )
        .frame(maxHeight: .infinity)
      } else {
        ArtworkFeedView(feed: .search(keyword, options: options), emptyMessage: "没有匹配的作品。")
      }
    }
    .background(ShaftTheme.background)
    .navigationTitle("搜索")
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        SearchFiltersButton(options: $options, keyword: keyword)
        SearchHistoryButton(scope: .artwork) { query in
          text = query
          submit(query)
        }
        NavigationLink {
          ArtistSearchView()
        } label: {
          Label("搜索画师", systemImage: "person.crop.circle")
        }
      }
    }
    .modifier(
      PixivSearchBar(
        text: $text, searchPresented: $searchPresented,
        prompt: "标签、关键词或作品 ID", submit: submit)
    )
    .onChange(of: text) { _, value in
      if value.isEmpty, searchPresented { keyword = "" }
    }
    .onAppear {
      if let query = initialQuery {
        initialQuery = nil
        text = query
        submit(query)
      }
    }
    .navigationDestination(item: $route) { route in
      if case .id(let id) = route { ArtworkDetailView(id: id, initial: nil) }
    }
    .navigationDestination(item: $artistRoute) { route in ArtistProfileView(route: route) }
    .navigationDestination(item: $novelID) { id in NovelDetailView(id: id, initial: nil) }
  }

  private func submit(_ query: String) {
    let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
    history.record(value, in: .artwork)
    if let id = Artwork.id(from: value) {
      route = .id(id)
    } else if let id = Artist.id(fromLink: value) {
      artistRoute = ArtistRoute(id: id)
    } else if let id = Novel.id(from: value) {
      novelID = id
    } else {
      keyword = value
    }
  }
}

struct ArtworkFeedView: View {
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  let feed: ArtworkFeed
  let emptyMessage: String
  var contentRevision: Int = 0

  private var ownBookmarks: Bool {
    if case .bookmarks(let owner, _, _) = feed { return session.user?.id == owner }
    return false
  }

  private var searchFilter: ContentFilter {
    var filter = preferences.filter
    if case .search(_, _, let options) = feed, let visibility = options.aiVisibility {
      filter.aiVisibility = visibility
    }
    return filter
  }

  var body: some View {
    let key = feed.snapshotKey(accountID: session.user?.id)
    let revision = session.revision
    let filter = searchFilter
    PagedFeedView(
      feed: feed, emptyMessage: emptyMessage,
      contentRevision: contentRevision &+ preferences.filterRevision,
      fallbackURL: feed.pixivWebURL,
      snapshot: key.map { key in
        {
          let cached: [Artwork] = await session.snapshots.load(for: key)
          return cached.filter { filter.allows($0) }
        }
      },
      loadPage: { feed, cursor, access in
        let page = try await session.client.feed(feed, cursor: cursor, access: access)
        if cursor == nil, let key, session.revision == revision, !Task.isCancelled {
          await session.snapshots.save(page.items, for: key)
        }
        return page.filtering { filter.allows($0) }
      }
    ) { items in
      ArtworkGrid(artworks: items, ownBookmarks: ownBookmarks)
    }
  }
}

struct PagedFeedView<Source: Hashable, Item: Identifiable & Sendable, Content: View>: View {
  @Environment(SessionStore.self) private var session
  let feed: Source
  let emptyMessage: String
  var contentRevision: Int = 0
  var usesAccount = true
  var fallbackURL: URL?
  var snapshot: FeedModel<Source, Item>.SnapshotReader? = nil
  let loadPage: FeedModel<Source, Item>.Loader
  @ViewBuilder let content: ([Item]) -> Content
  @State private var model = FeedModel<Source, Item>()

  private struct FeedIdentity: Hashable {
    let feed: Source
    let session: UUID
    let content: Int
  }

  var body: some View {
    ScrollView {
      VStack(spacing: 18) {
        if model.items.isEmpty {
          if model.isLoading {
            ProgressView("加载作品…")
              .frame(maxWidth: .infinity, minHeight: 300)
          } else if let error = model.error {
            ShaftStatus(title: "加载失败", icon: "wifi.exclamationmark", message: error) {
              Task { await refresh() }
            }
            .frame(minHeight: fallbackURL == nil ? 300 : 200)
            if let fallbackURL {
              Link(destination: fallbackURL) {
                Label("在 Pixiv 网页中打开", systemImage: "arrow.up.right")
                  .frame(minHeight: 44)
              }
            }
          } else {
            ShaftStatus(title: emptyMessage, icon: "photo.on.rectangle")
              .frame(minHeight: 300)
          }
        } else {
          if let error = model.error {
            ShaftStatus(title: "刷新失败", icon: "arrow.clockwise", message: error) {
              Task { await refresh() }
            }
          }
          content(model.items)
        }

        if model.isLoadingMore {
          ProgressView("加载下一页…")
            .frame(minHeight: 48)
        } else if model.cursor != nil {
          if let message = model.pagingError {
            Text(message).font(.footnote).foregroundStyle(ShaftTheme.muted)
          }
          Button(model.pagingError == nil ? "加载更多" : "重试下一页") {
            Task {
              await model.loadMore(
                feed, session: session, usesAccount: usesAccount, using: loadPage)
            }
          }
          .buttonStyle(ShaftPrimaryButton())
        }
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 12)
      .frame(maxWidth: 720)
      .frame(maxWidth: .infinity)
    }
    .background(ShaftTheme.background)
    .refreshable { await refresh() }
    .task(id: FeedIdentity(feed: feed, session: session.revision, content: contentRevision)) {
      await refresh()
    }
  }

  private func refresh() async {
    await model.load(
      feed, session: session, contentRevision: contentRevision, snapshot: snapshot,
      usesAccount: usesAccount, using: loadPage)
  }
}

struct ArtworkGrid: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.openWorkInSplitPane) private var openWork
  @Environment(LibraryStore.self) private var library
  let artworks: [Artwork]
  var ownBookmarks = false
  @State private var slideshow: ArtworkSlideshow.Playlist?
  @State private var batch: BatchWorkList?

  var body: some View {
    let columns = [
      GridItem(
        .adaptive(minimum: typeSize.isAccessibilitySize ? 240 : 128),
        spacing: 12, alignment: .top)
    ]
    LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
      ForEach(artworks) { artwork in
        card(for: artwork)
          .buttonStyle(.plain)
          .contextMenu {
            let saved = library.contains(artwork.id)
            Button {
              library.toggle(artwork)
            } label: {
              Label(saved ? "移出稍后再看" : "稍后再看", systemImage: "clock")
            }
            Button {
              batch = BatchWorkList(artworks: artworks, startingAt: artwork.id, ownBookmarks: ownBookmarks)
            } label: {
              Label("批量选择", systemImage: "checkmark.circle")
            }
            Menu {
              Button("从此作品开始") {
                slideshow = .init(artworks, startingAt: artwork.id, shuffled: false)
              }
              Button("随机放映") {
                slideshow = .init(artworks, startingAt: artwork.id, shuffled: true)
              }
            } label: {
              Label("幻灯片", systemImage: "play.rectangle")
            }
            ShareLink(item: artwork.pixivURL)
          }
          .accessibilityIdentifier("artwork-\(artwork.id)")
      }
    }
    .fullScreenCover(item: $slideshow) { playlist in
      ArtworkSlideshow(playlist: playlist)
    }
    .sheet(item: $batch) { list in
      NavigationStack { BatchWorkSelectionView(list: list) }
    }
  }

  @ViewBuilder
  private func card(for artwork: Artwork) -> some View {
    if let openWork {
      Button {
        openWork(.artwork(artwork))
      } label: {
        ArtworkCard(artwork: artwork)
      }
    } else {
      NavigationLink(value: ArtworkRoute.artwork(artwork)) { ArtworkCard(artwork: artwork) }
    }
  }
}

private struct ArtworkCard: View {
  let artwork: Artwork

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Color.clear
        .aspectRatio(1, contentMode: .fit)
        .overlay {
          PixivImage(
            url: artwork.thumbnail, maxPixels: 480,
            label: artwork.title, contentMode: .fill)
        }
        .clipped()
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(artwork.title)
          .font(ShaftTheme.title(15, relativeTo: .subheadline))
          .lineLimit(2)
        if !artwork.creator.isEmpty {
          Text(artwork.creator)
            .font(ShaftTheme.body(12, relativeTo: .caption))
            .foregroundStyle(ShaftTheme.muted)
            .lineLimit(1)
        }
      }
      .padding(12)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .background(ShaftTheme.surface)
    .clipShape(RoundedRectangle(cornerRadius: 22))
    .overlay {
      RoundedRectangle(cornerRadius: 22)
        .strokeBorder(ShaftTheme.border)
        .allowsHitTesting(false)
    }
    .contentShape(RoundedRectangle(cornerRadius: 22))
    .accessibilityElement(children: .combine)
  }
}

struct WorkTagsView: View {
  @Environment(SearchLibrary.self) private var history
  @Environment(TagSynonymStore.self) private var synonyms
  let tags: [String]
  var translations: [String: [String]]? = nil
  var novel = false

  private var scope: SearchScope { novel ? .novel : .artwork }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      tagLinks
      let matched = synonyms.matches(tags: tags, translations: translations)
      if !matched.isEmpty {
        DisclosureGroup("同义标签") {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(matched) { target in
              VStack(alignment: .leading, spacing: 4) {
                NavigationLink(target.name) { TagSearchResults(tag: target.name, novel: novel) }
                  .font(.subheadline.weight(.semibold))
                ForEach(target.synonyms) { alias in
                  Text(alias.remark.map { "\(alias.name) · \($0)" } ?? alias.name)
                    .font(.caption).foregroundStyle(ShaftTheme.muted)
                }
              }
              .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
          .padding(.top, 8)
        }
        .font(.subheadline)
      }
    }
  }

  private var tagLinks: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 8) {
        ForEach(tags.indices, id: \.self) { index in
          let tag = tags[index]
          NavigationLink {
            TagSearchResults(tag: tag, novel: novel)
          } label: {
            Text("#" + tag)
              .font(.subheadline)
              .lineLimit(1)
              .padding(.horizontal, 12)
              .frame(minHeight: 44)
              .background(ShaftTheme.surface, in: Capsule())
          }
          .buttonStyle(.plain)
          .contextMenu {
            let stored = history.entries(in: scope).first { $0.text == tag }
            Button(stored?.pinned == true ? "取消置顶标签" : "置顶标签") {
              history.toggleTag(tag, translation: translations?[tag]?.first, in: scope)
            }
          }
        }
      }
    }
    .scrollIndicators(.hidden)
  }
}

struct TagSearchResults: View {
  let tag: String
  let novel: Bool

  var body: some View {
    Group {
      if novel {
        NovelFeedView(feed: .search(tag, options: exactTagOptions), emptyMessage: "没有带此标签的小说。")
      } else {
        ArtworkFeedView(feed: .search(tag, options: exactTagOptions), emptyMessage: "没有带此标签的作品。")
      }
    }
    .navigationTitle("#" + tag)
  }

  private var exactTagOptions: SearchOptions {
    var settings = SearchOptions()
    settings.match = .exactTag
    return settings
  }
}
