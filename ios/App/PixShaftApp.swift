import ImageIO
import Observation
import OSLog
import PixShaftCore
import SwiftUI
import UIKit

@main
struct PixShaftApp: App {
  @UIApplicationDelegateAdaptor(WebDAVBackgroundDelegate.self) private var delegate
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.colorScheme) private var systemScheme
  @AppStorage("discoverPureBrowsing.v1") private var discoverPureBrowsing = false
  @State private var session = SessionStore()
  @State private var novelLibrary = NovelLibraryStore()
  @State private var readingStatistics = ReadingStatisticsStore()
  @State private var downloads = DownloadStore()
  @State private var plaza = PlazaConnection()
  @State private var selectedTab = AppTab.discover
  @State private var discoveryRoot = UUID()
  @State private var discoverySection = DiscoverSection.recommendations
  @State private var discoveryFeed = FeedModel<ArtworkFeed, Artwork>()
  @State private var discoveryPath = NavigationPath()
  @State private var link: PixivWorkLink?
  @State private var externalLinks = ExternalLinkInbox.shared

  var body: some Scene {
    let backups = delegate.backups
    let preferences = backups.preferences
    let library = backups.library
    let synonyms = backups.synonyms
    WindowGroup {
      Group {
        if preferences.locked {
          AppLockScreen()
        } else {
          TabView(selection: $selectedTab) {
            AppNavigation(resetID: discoveryRoot, path: $discoveryPath) {
              DiscoverView(
                openRankings: { discoveryPath.append(DiscoveryPage.rankings) },
                pureBrowsing: $discoverPureBrowsing, section: $discoverySection, feedModel: discoveryFeed)
                .environment(\.homeTabActive, selectedTab == .discover && discoveryPath.isEmpty
                               && !discoverPureBrowsing && link == nil)
                .toolbar(discoverPureBrowsing && discoveryPath.isEmpty ? .hidden : .automatic, for: .tabBar)
            }
            .tag(AppTab.discover)
            .tabItem { Label("首页", systemImage: "square.grid.2x2") }
            AppNavigation { SearchView() }
              .tag(AppTab.search)
              .tabItem { Label("搜索", systemImage: "magnifyingglass") }
            AppNavigation { NovelsView() }
              .tag(AppTab.novels)
              .tabItem { Label("小说", systemImage: "book.closed") }
            if preferences.showsRestrictedRanking {
              AppNavigation { RestrictedRankingView() }
                .tag(AppTab.restricted)
                .tabItem { Label("R-18", systemImage: "18.circle") }
            }
            AppNavigation { LibraryView() }
              .tag(AppTab.library)
              .tabItem { Label("我的", systemImage: "person.crop.circle") }
          }
          .modifier(DiscoveryTabMotion(
            enabled: selectedTab == .discover && discoveryPath.isEmpty && !discoverPureBrowsing))
          .onChange(of: preferences.showsRestrictedRanking) { _, enabled in
            if !enabled && selectedTab == .restricted { selectedTab = .discover }
          }
          .sheet(item: $link) { target in
            AppNavigation(allowsSplitView: false) {
              PixivLinkScreen(link: target)
                .toolbar {
                  ToolbarItem(placement: .cancellationAction) {
                    Button("关闭", systemImage: "xmark") { link = nil }
                      .labelStyle(.iconOnly)
                  }
                }
            }
          }
          .task(id: externalLinks.pending) {
            guard let url = externalLinks.pending else { return }
            externalLinks.pending = nil
            if let target = PixivWorkLink(url: url) {
              link = target
            } else if let source = WidgetArtworkSource(browseURL: url) {
              ExternalLinkInbox.log.notice("Open public widget feed \(source.rawValue, privacy: .public)")
              link = nil
              discoverPureBrowsing = false
              var path = NavigationPath()
              switch source {
              case .rankings:
                path.append(DiscoveryPage.rankings)
              case .recommendations:
                discoveryRoot = UUID()
                discoverySection = .recommendations
                discoveryFeed.discard()
              }
              discoveryPath = path
              selectedTab = .discover
            }
          }
        }
      }
      .onOpenURL { url in externalLinks.receive(url) }
      .tint(preferences.accent.color(in: preferences.appearance.scheme ?? systemScheme))
      .preferredColorScheme(preferences.appearance.scheme)
      .alert("搜索记录保存失败", isPresented: Binding(
        get: { backups.searches.failure != nil },
        set: { if !$0 { backups.searches.failure = nil } }
      )) {
        Button("好", role: .cancel) { backups.searches.failure = nil }
      } message: {
        Text(backups.searches.failure ?? "")
      }
      .alert("稍后再看保存失败", isPresented: Binding(
        get: { library.failure != nil },
        set: { if !$0 { library.failure = nil } }
      )) {
        Button("好", role: .cancel) { library.failure = nil }
      } message: {
        Text(library.failure ?? "")
      }
      .environment(session)
      .environment(library)
      .environment(backups.history)
      .environment(novelLibrary)
      .environment(readingStatistics)
      .environment(downloads)
      .environment(plaza)
      .environment(backups.searches)
      .environment(backups.artists)
      .environment(synonyms)
      .environment(preferences)
      .environment(backups)
      .task(id: synonyms.enabled) {
        if synonyms.enabled { await synonyms.load() }
      }
      .task {
        downloads.imageRoute = preferences.imageRoute
        session.startChangeSync()
        await downloads.start()
      }
      .onChange(of: preferences.imageRoute) { _, route in downloads.imageRoute = route }
      .onChange(of: session.revision, initial: true) { _, _ in
        backups.history.cloud.selectAccount(session.user?.id)
        plaza.select(session.user?.id)
      }
      .onChange(of: session.revision) { _, revision in
        discoveryFeed.discardIfScopeChanged(session: revision, contentRevision: preferences.filterRevision)
        if session.user == nil { discoverySection = .recommendations }
      }
      .onChange(of: preferences.filterRevision) { _, revision in
        discoveryFeed.discardIfScopeChanged(session: session.revision, contentRevision: revision)
      }
      .onChange(of: scenePhase) { _, phase in
        if phase == .background { preferences.lockWhenBackgrounded() }
        if phase == .active {
          backups.searches.loadIfNeeded()
          session.startChangeSync()
          backups.history.cloud.schedule()
          backups.schedule()
        }
      }
    }
  }

}

private struct RestrictedRankingView: View {
  @Environment(SessionStore.self) private var session
  @State private var ranking = RestrictedRanking.daily

  var body: some View {
    Group {
      if session.user != nil {
        EligibleArtworkFeed(
          source: .ranking(ranking),
          emptyMessage: "没有可显示的作品。内容范围由 Pixiv 账号设定。"
        ) { rankings }
      } else {
        ContentUnavailableView {
          Label("请先登录 Pixiv", systemImage: "18.circle")
        } description: {
          Text("仅显示当前 Pixiv 账号有权访问的排行。")
        } actions: {
          PixivSignInAction()
        }
      }
    }
    .navigationTitle("R-18 排行")
  }

  private var rankings: some View {
    BrowseSections(title: "R-18 排行", values: RestrictedRanking.allCases, selection: $ranking) { mode in
      switch mode {
      case .daily: "日榜"
      case .weekly: "周榜"
      case .male: "男性"
      case .female: "女性"
      case .ai: "AI"
      }
    }
  }
}

enum EligibleArtworkSource: Hashable {
  case ranking(RestrictedRanking)
  case search(String, SearchOptions)
}

struct EligibleArtworkFeed<Header: View>: View {
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var selection: EligibleArtworkRoute?
  let source: EligibleArtworkSource
  let emptyMessage: String
  @ViewBuilder var header: () -> Header

  private var ratedSearch: Bool {
    if case .search = source { return true }
    return false
  }

  var body: some View {
    if preferences.showsRestrictedRanking, let owner = session.user?.id {
      let revision = session.revision
      let ruleRevision = preferences.filterRevision
      let filter: ContentFilter = {
        var filter = preferences.filter
        if case .search(_, let options) = source, let visibility = options.aiVisibility {
          filter.aiVisibility = visibility
        }
        return filter
      }()
      PagedFeedView(
        feed: source, emptyMessage: emptyMessage, contentRevision: ruleRevision,
        partialEmptyMessage: ratedSearch ? "这几页没有符合筛选的作品，可继续查看后续结果。" : nil,
        header: header,
        loadPage: { source, cursor, access in
          guard preferences.showsRestrictedRanking, session.revision == revision,
                let access, !access.token.isEmpty else { throw PixivError.authenticationRequired }
          let batch: ArtworkBatch
          switch source {
          case .ranking(let mode):
            batch = try await session.client.restrictedRanking(mode, cursor: cursor, access: access)
          case .search(let keyword, let options):
            batch = try await session.client.eligibleSearch(
              keyword, options: options, cursor: cursor, access: access, filter: filter,
              mayContinue: {
                preferences.showsRestrictedRanking && session.revision == revision
                  && session.user?.id == owner && preferences.filterRevision == ruleRevision
              })
          }
          guard preferences.showsRestrictedRanking, session.revision == revision,
                preferences.filterRevision == ruleRevision else { throw CancellationError() }
          return batch.filtering { filter.allows($0) }
        }
      ) { items in
        ArtworkGrid(artworks: items, restrictedCard: { item, ratio, launch, namespace in
          AnyView(
            Button {
              guard preferences.showsRestrictedRanking, session.revision == revision,
                    session.user?.id == owner else { return }
              launch.capture()
              selection = EligibleArtworkRoute(id: item.id, owner: owner, revision: revision,
                                               namespace: namespace, launch: launch,
                                               ratio: ratio, policy: preferences.filterRevision,
                                               fromVisibleImage: launch.selected != nil)
            } label: {
              VStack(alignment: .leading, spacing: 4) {
                EligibleArtworkImage(url: item.uncroppedThumbnail ?? item.thumbnail,
                                     ratio: ratio, owner: owner, revision: revision,
                                     galleryArtworkID: item.id)
                Text(item.title).font(.caption.weight(.semibold)).lineLimit(1)
                Text(item.creator).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.bottom, 8)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("eligible.artwork.\(item.id)")
          )
        })
      }
      .id(revision)
      .navigationDestination(item: $selection) { route in
        let detail = EligibleArtworkDetail(route: route)
        if #available(iOS 18, *), !reduceMotion, route.fromVisibleImage {
          detail.navigationTransition(.zoom(sourceID: route.id, in: route.namespace))
            .onAppear { note("nativeZoom", route: route) }
        } else {
          detail.onAppear { note("standardPush", route: route) }
        }
      }
      .onChange(of: session.revision) { _, _ in
        selection?.launch.release()
        selection = nil
      }
    }
  }

  private func note(_ event: String, route: EligibleArtworkRoute) {
    #if DEBUG && targetEnvironment(simulator)
    if GalleryMotionFixture.ratedMotion {
      GalleryMotionFixture.note(event, id: route.id, x: Double(route.launch.selected?.size.width ?? 0))
    }
    #endif
    route.launch.release()
  }
}

private struct EligibleArtworkRoute: Hashable {
  let id: Int64
  let owner: Int64
  let revision: UUID
  let namespace: Namespace.ID
  let launch: GalleryLaunch
  let ratio: Double
  let policy: Int
  let fromVisibleImage: Bool
}

private struct EligibleArtworkDetail: View {
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  let route: EligibleArtworkRoute
  @State private var preview: UIImage?
  @State private var work: Artwork?
  @State private var failure: String?
  @State private var retry = 0
  @State private var pageIndex = 0

  init(route: EligibleArtworkRoute) {
    self.route = route
    _preview = State(initialValue: route.launch.selected)
  }

  private var allowed: Bool {
    preferences.showsRestrictedRanking && session.user?.id == route.owner
      && session.revision == route.revision && preferences.filterRevision == route.policy
  }

  var body: some View {
    Group {
      if !allowed {
        ContentUnavailableView("无法显示作品", systemImage: "lock")
      } else if let work {
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            if work.pages.indices.contains(pageIndex) {
              let page = work.pages[pageIndex]
              EligibleArtworkImage(
                url: page.image, ratio: pageIndex == 0 ? route.ratio
                  : GalleryLayout.imageRatio(width: page.width, height: page.height),
                owner: route.owner, revision: route.revision,
                fitsImage: true, openingCover: pageIndex == 0 ? preview : nil
              )
              .id(pageIndex)
            }
            if work.pages.count > 1 {
              HStack {
                Button("上一页", systemImage: "chevron.left") { pageIndex -= 1 }.disabled(pageIndex == 0)
                Spacer()
                Text("\(pageIndex + 1) / \(work.pages.count)").monospacedDigit()
                Spacer()
                Button("下一页", systemImage: "chevron.right") { pageIndex += 1 }
                  .disabled(pageIndex + 1 == work.pages.count)
              }
              .buttonStyle(.borderless)
            }
            Text(work.title).font(.headline).accessibilityIdentifier("eligible.detail.title")
            Text(work.creator).foregroundStyle(.secondary)
            if work.pages.count < work.pageCount {
              Text("Pixiv 未返回所有图片；可在官方页面查看账号有权访问的内容。").font(.footnote)
            }
            Link("在 Pixiv 打开", destination: work.pixivURL)
          }
          .padding(16).frame(maxWidth: 720)
        }
      } else if let failure {
        ShaftStatus(title: "无法加载作品", icon: "photo.badge.exclamationmark", message: failure) { retry += 1 }
      } else if let preview {
        ScrollView {
          Image(uiImage: preview).resizable().scaledToFit().frame(maxWidth: 720).padding(16)
            .accessibilityHidden(true)
          ProgressView("加载作品…")
        }
      } else {
        ProgressView("加载作品…")
      }
    }
    .navigationTitle("作品")
    .navigationBarTitleDisplayMode(.inline)
    .task(id: retry) {
      guard allowed else { return }
      failure = nil
      do {
        let item = try await session.request { access in
          try await session.client.eligibleArtwork(id: route.id, access: access)
        }
        guard allowed, !Task.isCancelled else { return }
        work = item
      } catch {
        if allowed, !Task.isCancelled { failure = error.localizedDescription }
      }
    }
    .onChange(of: allowed) { _, visible in
      if !visible {
        work = nil
        preview = nil
        route.launch.release()
      }
    }
    .onDisappear {
      preview = nil
      route.launch.release()
    }
  }
}

private struct EligibleArtworkImage: View {
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  let url: URL?
  let ratio: Double
  let owner: Int64
  let revision: UUID
  var fitsImage = false
  var galleryArtworkID: Int64?
  var openingCover: UIImage?
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var loadedURL: URL?
  @State private var image: UIImage?

  private var allowed: Bool {
    preferences.showsRestrictedRanking && session.user?.id == owner && session.revision == revision
  }

  var body: some View {
    let current = allowed && loadedURL == url ? image : nil
    return ShaftTheme.placeholder
      .aspectRatio(ratio, contentMode: .fit)
      .overlay {
        if allowed, let galleryArtworkID {
          GalleryReadingBitmap(image: current, id: galleryArtworkID)
        } else if allowed, current != nil || openingCover != nil {
          ZStack {
            if let openingCover {
              Image(uiImage: openingCover).resizable().scaledToFit()
            }
            if let current {
              Image(uiImage: current).resizable().aspectRatio(contentMode: fitsImage ? .fit : .fill)
                .transition(.opacity)
            }
          }
        } else {
          Image(systemName: "photo").foregroundStyle(.secondary)
        }
      }
      .clipShape(.rect(cornerRadius: 8))
      .accessibilityHidden(true)
      .task(id: allowed ? url : nil) {
        // A round trip can restart .task in the same gated, still-visible
        // cell. Its own decoded image is sufficient; don't clear it and
        // briefly paint a placeholder or request a duplicate.
        if allowed, loadedURL == url, image != nil { return }
        loadedURL = nil
        image = nil
        guard allowed, let url, let bytes = try? await session.client.image(at: url, route: .official),
              allowed, !Task.isCancelled else { return }
        let size = fitsImage ? 1800 : 840
        let decoder = Task.detached(priority: .userInitiated) { Self.decode(bytes, size: size) }
        let bitmap = await withTaskCancellationHandler { await decoder.value } onCancel: { decoder.cancel() }
        guard allowed, !Task.isCancelled, let bitmap else { return }
        withAnimation(fitsImage && !reduceMotion ? .easeOut(duration: 0.22) : nil) {
          loadedURL = url
          image = UIImage(cgImage: bitmap.image)
        }
      }
  }

  private struct Decoded: @unchecked Sendable { let image: CGImage }

  private nonisolated static func decode(_ data: Data, size: Int) -> Decoded? {
    // Never goes through the shared image cache or a proxy. This bitmap only
    // exists in the current eligible cell/route, isolated by session and setting.
    guard !Task.isCancelled, let source = CGImageSourceCreateWithData(
      data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary
    ), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: size,
      kCGImageSourceShouldCacheImmediately: true,
    ] as CFDictionary), !Task.isCancelled else { return nil }
    return Decoded(image: image)
  }
}

@MainActor @Observable
final class ExternalLinkInbox {
  static let shared = ExternalLinkInbox()
  static let log = Logger(subsystem: "org.pixshaft.ios", category: "navigation")
  var pending: URL?

  @discardableResult
  func receive(_ url: URL?) -> Bool {
    guard let url, PixivWorkLink(url: url) != nil || WidgetArtworkSource(browseURL: url) != nil else { return false }
    Self.log.notice("Received registered link")
    pending = url
    return true
  }
}

@MainActor
final class ExternalLinkSceneDelegate: NSObject, UIWindowSceneDelegate {
  func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
    ExternalLinkInbox.shared.receive(options.urlContexts.first?.url)
  }

  func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    ExternalLinkInbox.shared.receive(contexts.first?.url)
  }
}

private enum AppTab: Hashable { case discover, search, novels, restricted, library }
private enum DiscoveryPage: Hashable { case rankings }

enum ArtworkRoute: Hashable {
  case artwork(Artwork)
  case id(Int64)
}

enum SplitWork: Hashable {
  case artwork(Artwork)
  case novel(Novel)
}

private struct OpenSplitWorkKey: EnvironmentKey {
  static let defaultValue: (@MainActor (SplitWork) -> Void)? = nil
}

extension EnvironmentValues {
  var openWorkInSplitPane: (@MainActor (SplitWork) -> Void)? {
    get { self[OpenSplitWorkKey.self] }
    set { self[OpenSplitWorkKey.self] = newValue }
  }
}

struct AppNavigation<Content: View>: View {
  @Environment(AppPreferences.self) private var preferences
  var allowsSplitView = true
  var resetID: UUID? = nil
  private let externalPath: Binding<NavigationPath>?
  @ViewBuilder let content: () -> Content
  @State private var sidebarPath = NavigationPath()
  @State private var detailPath = NavigationPath()
  @State private var selected: SplitWork?
  @State private var columns = NavigationSplitViewVisibility.all

  init(allowsSplitView: Bool = true, resetID: UUID? = nil, path: Binding<NavigationPath>? = nil,
       @ViewBuilder content: @escaping () -> Content) {
    self.allowsSplitView = allowsSplitView
    self.resetID = resetID
    self.externalPath = path
    self.content = content
  }

  var body: some View {
    GeometryReader { geometry in
      if allowsSplitView, preferences.tabletTwoPane,
        geometry.size.width >= 920, geometry.size.width > geometry.size.height
      {
        splitView
      } else {
        sidebar
      }
    }
    .onChange(of: resetID) { _, _ in
      sidebarPath = NavigationPath()
      detailPath = NavigationPath()
      selected = nil
      columns = .all
    }
  }

  private var sidebar: some View {
    NavigationStack(path: externalPath ?? $sidebarPath) {
      content().id(resetID).modifier(PixShaftDestinations())
    }
  }

  private var splitView: some View {
    NavigationSplitView(columnVisibility: $columns) {
      sidebar
        .navigationSplitViewColumnWidth(min: 315, ideal: 410, max: 640)
        .environment(\.openWorkInSplitPane, select)
    } detail: {
      NavigationStack(path: $detailPath) {
        detail.modifier(PixShaftDestinations())
      }
    }
    .navigationSplitViewStyle(.balanced)
  }

  @ViewBuilder
  private var detail: some View {
    switch selected {
    case .artwork(let artwork):
      ArtworkDetailView(id: artwork.id, initial: artwork).id(artwork.id)
    case .novel(let novel):
      NovelDetailView(id: novel.id, initial: novel).id(novel.id)
    case nil:
      ContentUnavailableView("选择一个作品", systemImage: "rectangle.split.2x1")
    }
  }

  private func select(_ work: SplitWork) {
    detailPath = NavigationPath()
    selected = work
    columns = .all
  }
}

private struct PixShaftDestinations: ViewModifier {
  func body(content: Content) -> some View {
    content
      .navigationDestination(for: DiscoveryPage.self) { page in
        switch page {
        case .rankings: RankingsView()
        }
      }
      .navigationDestination(for: GalleryArtworkRoute.self) { route in
        GalleryArtworkDestination(route: route)
      }
      .navigationDestination(for: ArtworkRoute.self) { route in
        switch route {
        case .artwork(let artwork): ArtworkDetailView(id: artwork.id, initial: artwork)
        case .id(let id): ArtworkDetailView(id: id, initial: nil)
        }
      }
      .navigationDestination(for: NovelRoute.self) { route in
        switch route {
        case .shelf: NovelShelfView()
        case .detail(let novel): NovelDetailView(id: novel.id, initial: novel)
        case .id(let id): NovelDetailView(id: id, initial: nil)
        case .reader(let novel): NovelReaderView(source: .online(novel))
        case .marker(let novel, let page):
          NovelReaderView(source: .online(novel), startingServerPage: page)
        case .stored(let entry): NovelReaderView(source: .stored(entry))
        }
      }
      .navigationDestination(for: SeriesRoute.self) { route in
        SeriesView(route: route)
      }
      .navigationDestination(for: ArtistRoute.self) { route in
        ArtistProfileView(route: route)
      }
      .navigationDestination(for: PixivWorkLink.self) { link in
        PixivLinkScreen(link: link)
      }
      .navigationDestination(for: CommentRoute.self) { route in
        CommentView(route: route)
      }
  }
}

// Leave the glass, hit targets and selection animation to the system. On
// iPhone, scrolling into the feed gives the artwork the extra space.
private struct DiscoveryTabMotion: ViewModifier {
  let enabled: Bool
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.dynamicTypeSize) private var typeSize

  func body(content: Content) -> some View {
    #if compiler(>=6.2)
    if #available(iOS 26.0, *) {
      let allowCollapse = enabled && !reduceMotion && !voiceOver && !typeSize.isAccessibilitySize
      content.tabBarMinimizeBehavior(allowCollapse ? .onScrollDown : .never)
    } else {
      content
    }
    #else
    content
    #endif
  }
}

// Home installs a callback on each eligible card. Other feeds have no
// insertion target. Confirmations are scoped to the original feed generation.
private struct GalleryBookmarkConfirmationKey: EnvironmentKey {
  static let defaultValue: (@MainActor (PendingChange) -> Void)? = nil
}
private struct HomeRecommendationsKey: EnvironmentKey {
  static let defaultValue = false
}
private struct RelatedArtworkIDsKey: EnvironmentKey {
  static let defaultValue: Set<Int64> = []
}

extension EnvironmentValues {
  var galleryBookmarkConfirmation: (@MainActor (PendingChange) -> Void)? {
    get { self[GalleryBookmarkConfirmationKey.self] }
    set { self[GalleryBookmarkConfirmationKey.self] = newValue }
  }
  var homeRecommendations: Bool {
    get { self[HomeRecommendationsKey.self] }
    set { self[HomeRecommendationsKey.self] = newValue }
  }
  var relatedArtworkIDs: Set<Int64> {
    get { self[RelatedArtworkIDsKey.self] }
    set { self[RelatedArtworkIDsKey.self] = newValue }
  }
}
