import PixShaftCore
import SwiftUI

@main
struct PixShaftApp: App {
  @State private var session = SessionStore()
  @State private var library = LibraryStore()
  @State private var novelLibrary = NovelLibraryStore()
  @State private var downloads = DownloadStore()
  @State private var searches = SearchLibrary()

  var body: some Scene {
    WindowGroup {
      TabView {
        AppNavigation { DiscoverView() }
          .tabItem { Label("首页", systemImage: "square.grid.2x2") }
        AppNavigation { RankingsView() }
          .tabItem { Label("排行", systemImage: "chart.bar.xaxis") }
        AppNavigation { NovelsView() }
          .tabItem { Label("小说", systemImage: "book.closed") }
        AppNavigation { SearchView() }
          .tabItem { Label("搜索", systemImage: "magnifyingglass") }
        AppNavigation { LibraryView() }
          .tabItem { Label("我的", systemImage: "person.crop.circle") }
      }
      .tint(ShaftTheme.accent)
      .environment(session)
      .environment(library)
      .environment(novelLibrary)
      .environment(downloads)
      .environment(searches)
      .task { await downloads.start() }
    }
  }
}

enum ArtworkRoute: Hashable {
  case artwork(Artwork)
  case id(Int64)
}

private struct AppNavigation<Content: View>: View {
  @ViewBuilder let content: () -> Content

  var body: some View {
    NavigationStack {
      content()
        .navigationDestination(for: ArtworkRoute.self) { route in
          switch route {
          case .artwork(let artwork):
            ArtworkDetailView(id: artwork.id, initial: artwork)
          case .id(let id):
            ArtworkDetailView(id: id, initial: nil)
          }
        }
        .navigationDestination(for: NovelRoute.self) { route in
          switch route {
          case .detail(let novel):
            NovelDetailView(id: novel.id, initial: novel)
          case .id(let id):
            NovelDetailView(id: id, initial: nil)
          case .reader(let novel):
            NovelReaderView(source: .online(novel))
          case .stored(let entry):
            NovelReaderView(source: .stored(entry))
          }
        }
        .navigationDestination(for: SeriesRoute.self) { route in
          SeriesView(route: route)
        }
        .navigationDestination(for: ArtistRoute.self) { route in
          ArtistProfileView(route: route)
        }
        .navigationDestination(for: CommentRoute.self) { route in
          CommentView(route: route)
        }
    }
  }
}
