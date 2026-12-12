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
  @State private var session = SessionStore()
  @State private var novelLibrary = NovelLibraryStore()
  @State private var readingStatistics = ReadingStatisticsStore()
  @State private var downloads = DownloadStore()
  @State private var plaza = PlazaConnection()
  @State private var selectedTab = AppTab.discover
  @State private var discoveryRoot = UUID()
  @State private var rankingsRoot = UUID()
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
            AppNavigation(resetID: discoveryRoot) { DiscoverView { selectedTab = .rankings } }
              .tag(AppTab.discover)
              .tabItem { Label("首页", systemImage: "square.grid.2x2") }
            AppNavigation(resetID: rankingsRoot) { RankingsView() }
              .tag(AppTab.rankings)
              .tabItem { Label("排行", systemImage: "chart.bar.xaxis") }
            AppNavigation { NovelsView() }
              .tag(AppTab.novels)
              .tabItem { Label("小说", systemImage: "book.closed") }
            AppNavigation { SearchView() }
              .tag(AppTab.search)
              .tabItem { Label("搜索", systemImage: "magnifyingglass") }
            AppNavigation { LibraryView() }
              .tag(AppTab.library)
              .tabItem { Label("我的", systemImage: "person.crop.circle") }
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
              switch source {
              case .rankings:
                rankingsRoot = UUID()
                selectedTab = .rankings
              case .recommendations:
                discoveryRoot = UUID()
                selectedTab = .discover
              }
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

private enum AppTab: Hashable { case discover, rankings, novels, search, library }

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

private struct AppNavigation<Content: View>: View {
  @Environment(AppPreferences.self) private var preferences
  var allowsSplitView = true
  var resetID: UUID? = nil
  @ViewBuilder let content: () -> Content
  @State private var sidebarPath = NavigationPath()
  @State private var detailPath = NavigationPath()
  @State private var selected: SplitWork?
  @State private var columns = NavigationSplitViewVisibility.all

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
    NavigationStack(path: $sidebarPath) {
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
