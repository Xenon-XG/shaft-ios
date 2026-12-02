import PixShaftCore
import SwiftUI

struct DiscoverView: View {
  @Environment(SessionStore.self) private var session
  let openRankings: () -> Void
  @State private var section = DiscoverSection.recommendations

  private enum DiscoverSection: String, CaseIterable {
    case recommendations = "推荐"
    case latestArt = "最新插画"
    case latestManga = "最新漫画"

    var feed: ArtworkFeed {
      switch self {
      case .recommendations: .recommendations
      case .latestArt: .latest(.illustration)
      case .latestManga: .latest(.manga)
      }
    }
  }

  var body: some View {
    Group {
      if session.user != nil || section == .recommendations {
        ArtworkFeedView(feed: section.feed, emptyMessage: "暂时没有作品。") { header }
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            header
            ShaftStatus(title: "登录后浏览最新投稿", icon: "person.crop.circle")
            PixivSignInAction().frame(maxWidth: .infinity)
          }
          .padding(.horizontal, 20).padding(.vertical, 12).frame(maxWidth: 720)
          .frame(maxWidth: .infinity)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(ShaftTheme.background)
    .navigationTitle("发现")
    .toolbar { ToolbarItem(placement: .topBarTrailing) { GalleryOptionsButton() } }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 12) {
      RanksCover(open: openRankings)
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 8) { discoveryLinks }
        VStack(spacing: 6) { discoveryLinks }
      }
      BrowseSections(title: "发现分类", values: DiscoverSection.allCases, selection: $section) { $0.rawValue }
    }
  }

  @ViewBuilder
  private var discoveryLinks: some View {
    NavigationLink { DiscoveryViews() } label: { shortcut("热门与特辑", "sparkles") }
    NavigationLink { FollowingWorksView() } label: { shortcut("关注动态", "person.2") }
    NavigationLink { ShaftDiscoveryView().navigationTitle("Shaft 发现") } label: { shortcut("Shaft 发现", "safari") }
  }

  private func shortcut(_ title: String, _ symbol: String) -> some View {
    Label(title, systemImage: symbol)
      .font(.subheadline.weight(.medium)).fixedSize()
      .frame(maxWidth: .infinity, minHeight: 44)
      .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 12))
  }

}

struct RankingsView: View {
  @State private var mode = Ranking.daily
  @State private var category = ArtworkCategory.illustration
  @State private var day: Date?

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        BrowseSections(title: "排行类别", values: ArtworkCategory.allCases, selection: $category) {
          $0 == .illustration ? "插画" : "漫画"
        }
        Spacer()
        GalleryOptionsButton()
      }
      .padding(.horizontal, 20).frame(maxWidth: 720)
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
    ViewThatFits(in: .horizontal) {
      HStack { periods; Spacer(minLength: 8); dateButton }
      VStack(alignment: .leading, spacing: 0) { periods; dateButton }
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

  private var periods: some View {
    Picker("排行周期", selection: $mode) {
      Text("日榜").tag(Ranking.daily)
      Text("周榜").tag(Ranking.weekly)
      Text("月榜").tag(Ranking.monthly)
    }
    .pickerStyle(.segmented)
    .frame(minWidth: 154, maxWidth: 350, minHeight: 44)
  }

  private var dateButton: some View {
    HStack(spacing: 6) {
      Button { choosingDate = true } label: {
        Label(date?.formatted(.dateTime.month().day()) ?? "日期", systemImage: "calendar")
          .fixedSize().frame(minHeight: 44)
      }
      .accessibilityLabel(date?.formatted(date: .complete, time: .omitted) ?? "选择榜单日期")
      .accessibilityIdentifier("rankings.date")
      if date != nil {
        Button { date = nil } label: {
          Image(systemName: "arrow.counterclockwise").frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel("回到最新")
      }
    }
    .font(.subheadline.weight(.medium))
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
        searchLanding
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
        if !keyword.isEmpty { GalleryOptionsButton() }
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

  private var searchLanding: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        BrowseSectionTitle(title: "按类型查找")
        BrowseLinks {
          NavigationLink { ArtistSearchView() } label: {
            BrowseRow(title: "搜索画师", symbol: "paintbrush", detail: "画师名或 Pixiv 主页链接")
          }
          .accessibilityIdentifier("search.artists")
          Divider().padding(.leading, 54)
          NavigationLink { NovelsView() } label: {
            BrowseRow(title: "搜索小说", symbol: "book", detail: "标签、关键词或小说 ID")
          }
          .accessibilityIdentifier("search.novels")
        }
        let recent = history.entries(in: .artwork)
        if !recent.isEmpty {
          BrowseSectionTitle(title: "最近搜索").padding(.top, 8)
          BrowseLinks {
            ForEach(recent.prefix(6)) { entry in
              Button {
                text = entry.text
                submit(entry.text)
              } label: {
                BrowseRow(title: entry.text, symbol: entry.pinned ? "pin" : "clock.arrow.circlepath")
              }
            }
          }
        }
      }
      .padding(20).frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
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

struct ArtworkFeedView<Header: View>: View {
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  let feed: ArtworkFeed
  let emptyMessage: String
  var contentRevision: Int = 0
  let header: () -> Header

  init(feed: ArtworkFeed, emptyMessage: String, contentRevision: Int = 0,
       @ViewBuilder header: @escaping () -> Header = { EmptyView() }) {
    self.feed = feed
    self.emptyMessage = emptyMessage
    self.contentRevision = contentRevision
    self.header = header
  }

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
      header: header,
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

struct PagedFeedView<Source: Hashable, Item: Identifiable & Sendable, Content: View, Header: View>: View {
  @Environment(SessionStore.self) private var session
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var showsBackToTop = false
  let feed: Source
  let emptyMessage: String
  var contentRevision: Int = 0
  var usesAccount = true
  var fallbackURL: URL?
  var snapshot: FeedModel<Source, Item>.SnapshotReader? = nil
  let header: () -> Header
  let loadPage: FeedModel<Source, Item>.Loader
  @ViewBuilder let content: ([Item]) -> Content
  @State private var model = FeedModel<Source, Item>()

  init(
    feed: Source, emptyMessage: String, contentRevision: Int = 0, usesAccount: Bool = true,
    fallbackURL: URL? = nil, snapshot: FeedModel<Source, Item>.SnapshotReader? = nil,
    @ViewBuilder header: @escaping () -> Header = { EmptyView() },
    loadPage: @escaping FeedModel<Source, Item>.Loader, @ViewBuilder content: @escaping ([Item]) -> Content
  ) {
    self.feed = feed
    self.emptyMessage = emptyMessage
    self.contentRevision = contentRevision
    self.usesAccount = usesAccount
    self.fallbackURL = fallbackURL
    self.snapshot = snapshot
    self.header = header
    self.loadPage = loadPage
    self.content = content
  }

  private struct FeedIdentity: Hashable {
    let feed: Source
    let session: UUID
    let content: Int
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 12) {
          header()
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
            Button(model.pagingError == nil ? "加载更多" : "重试下一页") { nextPage() }
              .buttonStyle(ShaftPrimaryButton())
              .onAppear {
                if model.pageAddedItems, model.pagingError == nil { nextPage() }
              }
          }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .id("feed-start")
        .onGeometryChange(for: Bool.self) { geometry in
          geometry.frame(in: .scrollView).minY < -(geometry.bounds(of: .scrollView)?.height ?? 700)
        } action: { showsBackToTop = $0 }
      }
      .overlay(alignment: .bottomTrailing) {
        if showsBackToTop {
          Button {
            withAnimation(reduceMotion ? nil : .easeOut(duration: 0.22)) { proxy.scrollTo("feed-start", anchor: .top) }
          } label: {
            Image(systemName: "arrow.up").font(.headline)
              .frame(width: 44, height: 44).background(.regularMaterial, in: Circle())
          }
          .accessibilityLabel("回到顶部")
          .padding(16)
        }
      }
    }
    .background(ShaftTheme.background)
    .refreshable { await refresh() }
    .task(id: FeedIdentity(feed: feed, session: session.revision, content: contentRevision)) {
      await refresh()
    }
  }

  private func nextPage() {
    Task {
      await model.loadMore(feed, session: session, usesAccount: usesAccount, using: loadPage)
    }
  }

  private func refresh() async {
    await model.load(
      feed, session: session, contentRevision: contentRevision, snapshot: snapshot,
      usesAccount: usesAccount, using: loadPage)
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
