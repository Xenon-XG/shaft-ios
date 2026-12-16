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
                pureBrowsing: $discoverPureBrowsing)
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
  @Environment(AppPreferences.self) private var preferences
  @State private var ranking = RestrictedRanking.daily

  var body: some View {
    Group {
      if let user = session.user {
        PagedFeedView(
          feed: ranking, emptyMessage: "没有可显示的作品。内容范围由 Pixiv 账号设定。",
          contentRevision: preferences.filterRevision,
          header: { rankings },
          loadPage: { mode, cursor, access in
            let feed = try await session.client.restrictedRanking(mode, cursor: cursor, access: access)
            return feed.filtering { preferences.filter.allows($0) }
          }
        ) { items in
          ForEach(items) { artwork in
            Link(destination: artwork.pixivURL) {
              HStack(spacing: 12) {
                RestrictedRankingThumbnail(url: artwork.thumbnail)
                  .frame(width: 60, height: 60)
                  .clipShape(.rect(cornerRadius: 8))
                VStack(alignment: .leading, spacing: 4) {
                  Text(artwork.title).font(.headline).lineLimit(2)
                  Text(artwork.creator).font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "arrow.up.right").font(.caption).accessibilityHidden(true)
              }
              .padding(10)
              .frame(maxWidth: .infinity, alignment: .leading)
              .background(ShaftTheme.surface, in: .rect(cornerRadius: 12))
            }
          }
        }
        .id(user.id)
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

private struct RestrictedRankingThumbnail: View {
  @Environment(SessionStore.self) private var session
  let url: URL?
  @State private var image: UIImage?

  var body: some View {
    ZStack {
      ShaftTheme.placeholder
      if let image {
        Image(uiImage: image).resizable().scaledToFill()
      } else {
        Image(systemName: "photo").foregroundStyle(.secondary)
      }
    }
    .clipped()
    .accessibilityHidden(true)
    .task(id: url) {
      image = nil
      guard let url, let bytes = try? await session.client.image(at: url, route: .official),
        !Task.isCancelled else { return }
      image = UIImage(data: bytes)
    }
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

private struct GalleryBookmarkIntentKey: EnvironmentKey {
  static let defaultValue: (@MainActor (PendingChange) -> Void)? = nil
}

private struct GallerySuggestionShelfKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  var gallerySuggestionShelfVisible: Bool {
    get { self[GallerySuggestionShelfKey.self] }
    set { self[GallerySuggestionShelfKey.self] = newValue }
  }

  var galleryBookmarkIntent: (@MainActor (PendingChange) -> Void)? {
    get { self[GalleryBookmarkIntentKey.self] }
    set { self[GalleryBookmarkIntentKey.self] = newValue }
  }
}

// No card chrome or feed insertion: after a confirmed heart tap, show only
// decoded thumbnails in a temporary shelf above the tab bar. Never auto-open.
@MainActor
struct DiscoveryBookmarkPreviews: ViewModifier {
  let enabled: Bool
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  @Environment(\.openWorkInSplitPane) private var openWork
  @Environment(\.scenePhase) private var phase
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.dynamicTypeSize) private var typeSize
  @AppStorage("discover.relatedAfterHeart.v1") private var optedIn = true
  @State private var cue: BookmarkPreviewCue?
  @State private var covers: [Cover] = []

  @MainActor private final class Cover: Identifiable {
    nonisolated let id: Int64
    let artwork: Artwork
    let image: UIImage

    init(artwork: Artwork, image: UIImage) {
      id = artwork.id
      self.artwork = artwork
      self.image = image
    }
  }

  private var eligible: Bool {
    enabled && optedIn && session.user != nil && phase == .active
  }

  private var confirmed: UUID? {
    guard eligible, let cue, cue.changeID == session.lastSyncedArtworkBookmark else { return nil }
    return cue.changeID
  }

  func body(content: Content) -> some View {
    content
      .environment(\.gallerySuggestionShelfVisible, confirmed != nil && !covers.isEmpty)
      .environment(\.galleryBookmarkIntent, { change in
        reset()
        if eligible { cue = BookmarkPreviewCue(change, session: session.revision) }
      })
      .overlay(alignment: .bottom) {
        if confirmed != nil && !covers.isEmpty {
          shelf
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
            .task(id: voiceOver) {
              guard !voiceOver else { return }
              do { try await Task.sleep(for: .seconds(5)) } catch { return }
              dismissShelf()
            }
        }
      }
      .task(id: confirmed) {
        guard let ticket = cue, current(ticket) else { return }
        await load(ticket)
      }
      .onChange(of: eligible) { _, active in if !active { reset() } }
      .onChange(of: session.revision) { _, _ in reset() }
      .onChange(of: preferences.filterRevision) { _, _ in reset() }
      .onDisappear { reset() }
  }

  private var shelf: some View {
    HStack(spacing: 6) {
      if !typeSize.isAccessibilitySize {
        Text("相似作品").font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.78)
          .padding(.horizontal, 4)
      }
      ForEach(covers) { cover in
        Group {
          if let openWork {
            Button { openWork(.artwork(cover.artwork)); reset() } label: { thumbnail(cover) }
          } else {
            NavigationLink(value: ArtworkRoute.artwork(cover.artwork)) { thumbnail(cover) }
          }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("相似作品，\(cover.artwork.title)，\(cover.artwork.creator)")
        .accessibilityIdentifier("discover.similar.\(cover.id)")
      }
      Button(action: dismissShelf) {
        Image(systemName: "xmark").font(.footnote.weight(.medium))
          .frame(width: 44, height: 44).contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityLabel("收起相似作品")
      .accessibilityIdentifier("discover.hideSimilar")
    }
    .padding(6)
    .background {
      let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)
      if reduceTransparency { shape.fill(ShaftTheme.surface) }
      else { shape.fill(.regularMaterial) }
    }
    .padding(.horizontal, 8)
    .padding(.bottom, 10)
  }

  private func thumbnail(_ cover: Cover) -> some View {
    Image(uiImage: cover.image).resizable().scaledToFill()
      .frame(width: 46, height: 46).clipShape(.rect(cornerRadius: 11))
  }

  private func reset() {
    cue = nil
    covers = []
  }

  private func dismissShelf() {
    withAnimation(reduceMotion ? nil : .easeOut(duration: 0.18)) { reset() }
  }

  private func current(_ ticket: BookmarkPreviewCue) -> Bool {
    !Task.isCancelled && cue == ticket && ticket.accepts(
      confirmation: confirmed, session: session.revision,
      pending: session.pendingChange(.artworkBookmark, targetID: ticket.artworkID))
  }

  private func load(_ ticket: BookmarkPreviewCue) async {
    do {
      let page: ArtworkBatch = try await session.request { access in
        guard let access else { throw PixivError.authenticationRequired }
        return try await session.client.feed(.related(ticket.artworkID), cursor: nil, access: access)
      }
      guard current(ticket) else { return }
      let works = ticket.candidates(in: page.items, filter: preferences.filter)
      let route = preferences.imageRoute
      let client = session.client
      await ticket.collectCovers(count: works.count) { index -> Cover? in
        let artwork = works[index]
        guard !Task.isCancelled, let url = artwork.thumbnail,
              let image = try? await ArtworkImageCache.shared.image(
                at: url, size: 160, client: client, route: route, cacheThumbnail: true)
        else { return nil }
        return Cover(artwork: artwork, image: image)
      } present: { decoded in
        guard current(ticket) else { return }
        #if DEBUG && targetEnvironment(simulator)
        if GalleryMotionFixture.bookmark {
          GalleryMotionFixture.note("covers", id: ticket.artworkID, x: Double(decoded.count))
        }
        #endif
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.26)) { covers = decoded }
      }
    } catch {
      // Related content is optional. Never report a second network error
      // as a failed bookmark or replace the user's current feed.
    }
  }
}
