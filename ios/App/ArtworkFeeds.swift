import PixShaftCore
import SwiftUI

struct DiscoverView: View {
  @Environment(SessionStore.self) private var session
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let openRankings: () -> Void
  @State private var section = DiscoverSection.recommendations
  @State private var destination: DiscoveryDestination?
  @AppStorage("discoverPureBrowsing.v1") private var pureBrowsing = false

  private enum DiscoveryDestination: Hashable {
    case trending, following, shaft
  }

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
        // Keep a single feed and scroll container alive as the chrome changes.
        // No hero/header is inserted above the artwork, even in normal mode.
        GeometryReader { geometry in
          ArtworkFeedView(feed: section.feed, emptyMessage: "暂时没有作品。", immersive: pureBrowsing)
            .overlay(alignment: .top) {
              if pureBrowsing {
                LinearGradient(colors: [ShaftTheme.background.opacity(0.82), .clear],
                               startPoint: .top, endPoint: .bottom)
                  .frame(height: geometry.safeAreaInsets.top + 10)
                  .allowsHitTesting(false)
                  .accessibilityHidden(true)
              }
            }
            .overlay(alignment: .bottomLeading) {
              ZStack {
                if pureBrowsing {
                  Button { pureBrowsing = false } label: {
                    Label("退出纯看图", systemImage: "rectangle.compress.vertical")
                      .labelStyle(.iconOnly)
                      .frame(width: 44, height: 44)
                      .contentShape(Circle())
                  }
                  .buttonStyle(.plain)
                  .modifier(DiscoverExitSurface())
                  .accessibilityIdentifier("discover.exitPureBrowsing")
                  .padding(14)
                  .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
              }
              .animation(reduceMotion ? nil : .easeOut(duration: 0.2), value: pureBrowsing)
            }
            .ignoresSafeArea(.container, edges: pureBrowsing ? .top : [])
        }
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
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
    .navigationTitle(section.rawValue)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(pureBrowsing ? .hidden : .automatic, for: .navigationBar)
    .toolbar {
      if !pureBrowsing {
        ToolbarItem(placement: .topBarLeading) { exploreMenu }
        ToolbarTitleMenu {
          Picker("发现分类", selection: $section) {
            ForEach(DiscoverSection.allCases, id: \.self) { source in
              Text(source.rawValue).tag(source)
            }
          }
          .pickerStyle(.inline)
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
          GalleryOptionsButton()
          if session.user != nil || section == .recommendations {
            Button {
              pureBrowsing = true
            } label: {
              Label("纯看图", systemImage: "rectangle.expand.vertical")
                .labelStyle(.iconOnly)
            }
            .accessibilityIdentifier("discover.pureBrowsing")
          }
        }
      }
    }
    .navigationDestination(item: $destination) { target in
      switch target {
      case .trending: DiscoveryViews()
      case .following: FollowingWorksView()
      case .shaft: ShaftDiscoveryView().navigationTitle("Shaft 发现")
      }
    }
    .onChange(of: session.user?.id) { _, userID in
      if userID == nil { section = .recommendations }
    }
  }

  private var exploreMenu: some View {
    Menu {
      Button(action: openRankings) {
        Label("作品排行榜", systemImage: "chart.bar.xaxis")
      }
      .accessibilityIdentifier("discover.rankings")
      Button { destination = .trending } label: {
        Label("热门与特辑", systemImage: "flame")
      }
      .accessibilityIdentifier("discover.trending")
      Button { destination = .following } label: {
        Label("关注动态", systemImage: "person.2")
      }
      .accessibilityIdentifier("discover.following")
      Divider()
      Button { destination = .shaft } label: {
        Label("Shaft 发现", systemImage: "safari")
      }
      .accessibilityIdentifier("discover.shaft")
    } label: {
      Label("探索", systemImage: "safari")
        .labelStyle(.titleAndIcon)
    }
    .accessibilityIdentifier("discover.explore")
    .accessibilityHint("作品排行榜、热门与特辑、关注动态和 Shaft 发现")
  }
}

// Native toolbars provide their own material. Only the standalone exit control
// floats on the artwork, so it alone needs an explicit adaptive surface.
private struct DiscoverExitSurface: ViewModifier {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast

  func body(content: Content) -> some View {
    if reduceTransparency || contrast == .increased {
      content
        .background(ShaftTheme.surface, in: Circle())
        .overlay { Circle().strokeBorder(Color.primary.opacity(0.5), lineWidth: 1) }
    } else {
      #if compiler(>=6.2)
      if #available(iOS 26.0, *) {
        content.glassEffect(.regular.interactive(!reduceMotion), in: Circle())
      } else {
        content.background(.regularMaterial, in: Circle())
      }
      #else
      content.background(.regularMaterial, in: Circle())
      #endif
    }
  }
}

struct RankingsView: View {
  @State private var mode = Ranking.daily
  @State private var category = ArtworkCategory.illustration
  @State private var day: Date?

  var body: some View {
    VStack(spacing: 0) {
      BrowseSections(title: "排行类别", values: ArtworkCategory.allCases, selection: $category) {
        $0 == .illustration ? "插画" : "漫画"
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
      ToolbarItemGroup(placement: .topBarTrailing) {
        GalleryOptionsButton()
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
  @State private var draftDate: Date?

  var body: some View {
    VStack(spacing: 2) {
      ViewThatFits(in: .horizontal) {
        HStack { periods; Spacer(minLength: 8); dateButton }
        VStack(alignment: .leading, spacing: 0) { periods; dateButton }
      }
      if let date {
        HStack {
          stepDay(-1, from: date)
          stepDay(1, from: date)
          Spacer(minLength: 8)
          Button { self.date = nil } label: {
            Label("回到最新", systemImage: "clock.arrow.circlepath")
              .font(.subheadline.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
          }
          .accessibilityIdentifier("rankings.latest")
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
            get: { draftDate ?? Date() }, set: { draftDate = $0 }
          ), in: ...Date(), displayedComponents: .date
        )
        .datePickerStyle(.graphical)
        .padding(20)
        .navigationTitle("选择榜单日期")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("取消", systemImage: "xmark") { choosingDate = false }
              .labelStyle(.iconOnly)
          }
          ToolbarItem(placement: .confirmationAction) {
            Button("完成", systemImage: "checkmark") {
              date = draftDate
              choosingDate = false
            }
            .labelStyle(.iconOnly)
            .accessibilityIdentifier("rankings.dateDone")
          }
        }
      }
      .presentationDetents([.medium, .large])
      .presentationDragIndicator(.visible)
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
    Button {
      draftDate = date
      choosingDate = true
    } label: {
      Label(date?.formatted(.dateTime.month().day()) ?? "最新", systemImage: "calendar")
        .font(.subheadline.weight(.semibold))
        .fixedSize().padding(.horizontal, 12).padding(.vertical, 7)
        .background(.tint.opacity(0.08), in: Capsule())
        .frame(minHeight: 44).contentShape(Rectangle())
    }
    .accessibilityLabel("选择榜单日期")
    .accessibilityValue(date?.formatted(date: .complete, time: .omitted) ?? "最新")
    .accessibilityIdentifier("rankings.date")
  }

  private func stepDay(_ offset: Int, from day: Date) -> some View {
    let calendar = Calendar.current
    let next = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: day))
    return Button {
      if let next { date = next }
    } label: {
      Label(offset < 0 ? "前一天" : "后一天", systemImage: offset < 0 ? "chevron.left" : "chevron.right")
        .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
    }
    .disabled(next.map { $0 > calendar.startOfDay(for: .now) } ?? true)
    .accessibilityIdentifier(offset < 0 ? "rankings.previousDay" : "rankings.nextDay")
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
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var text = ""
  @State private var keyword = ""
  @State private var searchPresented = false
  @State private var options = SearchOptions()
  @State private var direct: PixivWorkLink?
  @State private var invalidLink = false
  @State private var initialQuery: String?

  init(query: String? = nil) {
    _initialQuery = State(initialValue: query)
  }

  var body: some View {
    Group {
      if keyword.isEmpty {
        searchLanding
      } else {
        ArtworkFeedView(feed: .search(keyword, options: options), emptyMessage: "没有匹配的作品。") {
          searchDestinations
          SearchQuickFilters(options: $options, keyword: keyword)
        }
      }
    }
    .background(ShaftTheme.background)
    .navigationTitle("搜索")
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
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
        prompt: "标签、关键词、ID 或链接", submit: submit, openID: open)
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
    .navigationDestination(item: $direct) { link in PixivLinkScreen(link: link) }
    .alert("无法识别链接", isPresented: $invalidLink) {
      Button("好", role: .cancel) {}
    } message: {
      Text("请粘贴一条 Pixiv 作品、画师或小说链接。")
    }
  }

  private var searchLanding: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        searchDestinations
        SearchQuickFilters(options: $options, keyword: keyword)
        HStack(spacing: 12) {
          Image(systemName: "link").font(.headline).foregroundStyle(.tint).accessibilityHidden(true)
          Text("Pixiv 链接或作品 ID").font(.subheadline.weight(.medium))
          Spacer(minLength: 4)
          PasteButton(payloadType: String.self) { values in
            guard let value = values.first?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return }
            text = value
            if value.contains("://") || Int64(value) != nil {
              submit(value)
            } else {
              searchPresented = true
            }
          }
          .accessibilityLabel("粘贴 Pixiv 链接或作品 ID")
          .accessibilityIdentifier("search.paste")
        }
        .padding(14)
        .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 15))
        let entries = history.entries(in: .artwork)
        rememberedSearches("已固定", entries: entries.filter(\.pinned))
        rememberedSearches("最近搜索", entries: entries.filter { !$0.pinned })
      }
      .padding(20).frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
  }

  private var searchDestinations: some View {
    Group {
      if typeSize.isAccessibilitySize {
        VStack(spacing: 2) { destinationButtons }
      } else {
        HStack(alignment: .top, spacing: 8) { destinationButtons }
      }
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("搜索类型")
  }

  @ViewBuilder private var destinationButtons: some View {
    Button { searchPresented = true } label: {
      BrowseShortcutLabel(title: "作品", symbol: "photo.on.rectangle", selected: true)
    }
    .accessibilityLabel("搜索作品")
    .accessibilityAddTraits(.isSelected)
    .accessibilityIdentifier("search.artworks")
    NavigationLink { ArtistSearchView(query: destinationQuery) } label: {
      BrowseShortcutLabel(title: "画师", symbol: "paintbrush.fill")
    }
    .accessibilityLabel("搜索画师")
    .accessibilityIdentifier("search.artists")
    NavigationLink { NovelsView(query: destinationQuery) } label: {
      BrowseShortcutLabel(title: "小说", symbol: "book.fill")
    }
    .accessibilityLabel("搜索小说")
    .accessibilityIdentifier("search.novels")
  }

  private var destinationQuery: String? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? nil : value
  }

  @ViewBuilder private func rememberedSearches(_ title: String, entries: [RememberedSearch]) -> some View {
    if !entries.isEmpty {
      BrowseSectionTitle(title: title).padding(.top, 8)
      BrowseLinks {
        ForEach(entries.prefix(6)) { entry in
          Button {
            text = entry.text
            submit(entry.text)
          } label: {
            BrowseRow(title: entry.text, symbol: entry.pinned ? "pin.fill" : "clock",
                      detail: entry.tagTranslation)
          }
          .accessibilityIdentifier("search.entry.\(entry.id)")
          .contextMenu {
            Button(entry.pinned ? "取消固定" : "固定搜索", systemImage: entry.pinned ? "pin.slash" : "pin") {
              history.togglePin(entry, in: .artwork)
            }
          }
        }
      }
    }
  }

  private func submit(_ query: String) {
    let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if let id = Int64(value), id > 0 {
      open(.artwork(id))
    } else if value.contains("://") {
      guard let link = PixivWorkLink(searchInput: value) else {
        invalidLink = true
        return
      }
      open(link)
    } else {
      history.record(value, in: .artwork)
      keyword = value
    }
  }

  private func open(_ link: PixivWorkLink) {
    switch link {
    case .artwork(let id): history.record(String(id), in: .artwork)
    case .artist(let id): history.record(String(id), in: .artist)
    case .novel(let id): history.record(String(id), in: .novel)
    }
    direct = link
  }
}

struct ArtworkFeedView<Header: View>: View {
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  let feed: ArtworkFeed
  let emptyMessage: String
  var contentRevision: Int = 0
  let header: () -> Header
  var immersive = false

  init(feed: ArtworkFeed, emptyMessage: String, contentRevision: Int = 0, immersive: Bool = false,
       @ViewBuilder header: @escaping () -> Header = { EmptyView() }) {
    self.feed = feed
    self.emptyMessage = emptyMessage
    self.contentRevision = contentRevision
    self.immersive = immersive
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
      immersive: immersive,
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
  @State private var animatedArrivalRevision: Int?
  let feed: Source
  let emptyMessage: String
  var contentRevision: Int = 0
  var usesAccount = true
  var fallbackURL: URL?
  var immersive = false
  var snapshot: FeedModel<Source, Item>.SnapshotReader? = nil
  let header: () -> Header
  let loadPage: FeedModel<Source, Item>.Loader
  @ViewBuilder let content: ([Item]) -> Content
  @State private var model = FeedModel<Source, Item>()

  init(
    feed: Source, emptyMessage: String, contentRevision: Int = 0, usesAccount: Bool = true,
    fallbackURL: URL? = nil, immersive: Bool = false,
    snapshot: FeedModel<Source, Item>.SnapshotReader? = nil,
    @ViewBuilder header: @escaping () -> Header = { EmptyView() },
    loadPage: @escaping FeedModel<Source, Item>.Loader, @ViewBuilder content: @escaping ([Item]) -> Content
  ) {
    self.feed = feed
    self.emptyMessage = emptyMessage
    self.contentRevision = contentRevision
    self.usesAccount = usesAccount
    self.fallbackURL = fallbackURL
    self.immersive = immersive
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
              .environment(\.galleryPureBrowsing, immersive)
              .environment(\.galleryArrival, GalleryArrival(
                revision: model.arrivalRevision,
                ids: animatedArrivalRevision == model.arrivalRevision
                  ? model.arrivalIDs.compactMap { $0 as? Int64 } : []))
          }

          if model.isLoadingMore {
            ProgressView("加载下一页…")
              .frame(minHeight: 48)
          } else if model.cursor != nil {
            if let message = model.pagingError {
              Text(message).font(.footnote).foregroundStyle(ShaftTheme.muted)
            }
            Button(model.pagingError == nil ? "加载更多" : "重试下一页",
                   systemImage: model.pagingError == nil ? "arrow.down" : "arrow.clockwise") { nextPage() }
              .buttonStyle(ShaftPrimaryButton())
              .onAppear {
                if model.pageAddedItems, model.pagingError == nil { nextPage() }
              }
          }
        }
        .padding(.horizontal, immersive ? 4 : 20)
        .padding(.vertical, immersive ? 4 : 12)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .id("feed-start")
        .onGeometryChange(for: Bool.self) { geometry in
          geometry.frame(in: .scrollView).minY < -(geometry.bounds(of: .scrollView)?.height ?? 700)
        } action: { showsBackToTop = $0 }
      }
      .overlay(alignment: .bottomTrailing) {
        if showsBackToTop && !immersive {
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
      .onChange(of: feed) { _, _ in proxy.scrollTo("feed-start", anchor: .top) }
    }
    .background(ShaftTheme.background)
    .refreshable { await refresh(animateArrival: true) }
    .task(id: FeedIdentity(feed: feed, session: session.revision, content: contentRevision)) {
      await refresh()
    }
  }

  private func nextPage() {
    Task {
      await model.loadMore(feed, session: session, usesAccount: usesAccount, using: loadPage)
    }
  }

  private func refresh(animateArrival: Bool = false) async {
    animatedArrivalRevision = nil
    let previousRevision = model.arrivalRevision
    await model.load(
      feed, session: session, contentRevision: contentRevision, snapshot: snapshot,
      usesAccount: usesAccount, using: loadPage)
    if animateArrival, !Task.isCancelled, model.arrivalRevision != previousRevision {
      animatedArrivalRevision = model.arrivalRevision
    }
  }
}

// Only cards new to a successful first page receive a cue; pagination and unchanged refreshes do not.
struct GalleryArrival: Equatable, Sendable {
  var revision = 0
  var ids: [Int64] = []
}

private struct GalleryPureBrowsingKey: EnvironmentKey {
  static let defaultValue = false
}

private struct GalleryArrivalKey: EnvironmentKey {
  static let defaultValue = GalleryArrival()
}

extension EnvironmentValues {
  var galleryPureBrowsing: Bool {
    get { self[GalleryPureBrowsingKey.self] }
    set { self[GalleryPureBrowsingKey.self] = newValue }
  }

  var galleryArrival: GalleryArrival {
    get { self[GalleryArrivalKey.self] }
    set { self[GalleryArrivalKey.self] = newValue }
  }
}

struct GalleryArrivalMotion: ViewModifier {
  @Environment(\.galleryArrival) private var arrival
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let artworkID: Int64
  @State private var latestArrival: Int?
  @State private var appeared = true

  func body(content: Content) -> some View {
    let index = arrival.ids.firstIndex(of: artworkID)
    content
      .offset(x: !reduceMotion && !appeared ? ((index ?? 0).isMultiple(of: 2) ? -20 : 20) : 0)
      .opacity(reduceMotion || appeared ? 1 : 0.30)
      .task(id: arrival) {
        guard !reduceMotion, let index, latestArrival != arrival.revision else {
          appeared = true
          return
        }
        latestArrival = arrival.revision
        appeared = false
        do {
          try await Task.sleep(for: .milliseconds(12 + index * 23))
          try Task.checkCancellation()
          withAnimation(.easeOut(duration: 0.27)) { appeared = true }
        } catch {
          appeared = true
        }
      }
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
