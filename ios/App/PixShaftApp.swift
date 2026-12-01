import PixShaftCore
import SwiftUI

@main
struct PixShaftApp: App {
  @State private var session = SessionStore()
  @State private var library = LibraryStore()

  var body: some Scene {
    WindowGroup {
      TabView {
        ArtworkStack { DiscoverView() }
          .tabItem { Label("首页", systemImage: "square.grid.2x2") }
        ArtworkStack { RankingsView() }
          .tabItem { Label("排行", systemImage: "chart.bar.xaxis") }
        ArtworkStack { SearchView() }
          .tabItem { Label("搜索", systemImage: "magnifyingglass") }
        ArtworkStack { LibraryView() }
          .tabItem { Label("我的", systemImage: "person.crop.circle") }
      }
      .tint(ShaftTheme.accent)
      .environment(session)
      .environment(library)
    }
  }
}

enum ArtworkRoute: Hashable {
  case artwork(Artwork)
  case id(Int64)
}

private struct ArtworkStack<Content: View>: View {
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
    }
  }
}
