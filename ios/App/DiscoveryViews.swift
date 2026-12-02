import PixShaftCore
import SafariServices
import SwiftUI

struct DiscoveryViews: View {
  @Environment(SessionStore.self) private var session
  @State private var showsTags = true
  @State private var tags = TrendingContent.illustration
  @State private var spotlight = ArtworkCategory.illustration
  @State private var reading: SpotlightArticle?

  var body: some View {
    VStack(spacing: 0) {
      Picker("发现内容", selection: $showsTags) {
        Text("热门标签").tag(true)
        Text("Pixivision 特辑").tag(false)
      }
      .pickerStyle(.segmented)
      .frame(minHeight: 48)
      .padding(.horizontal, 20)
      .frame(maxWidth: 720)
      if session.user != nil {
        if showsTags { trendingTags } else { featuredArticles }
      } else {
        ScrollView {
          VStack(spacing: 0) {
            ShaftStatus(title: "登录后浏览热门标签和特辑", icon: "sparkle.magnifyingglass")
            PixivSignInAction()
          }
          .padding(20)
          .frame(maxWidth: .infinity)
        }
      }
    }
    .background(ShaftTheme.background)
    .navigationTitle("热门与特辑")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        NavigationLink {
          CompanionServicesView()
        } label: {
          Label("FANBOX 与 COMIC", systemImage: "rectangle.stack")
        }
      }
    }
    .sheet(item: $reading) { article in
      ServiceBrowser(url: article.url) { reading = nil }.ignoresSafeArea()
    }
  }

  private var trendingTags: some View {
    Group {
      Picker("标签类型", selection: $tags) {
        Text("插画").tag(TrendingContent.illustration)
        Text("小说").tag(TrendingContent.novel)
      }
      .pickerStyle(.segmented)
      .frame(minHeight: 48)
      .padding(.horizontal, 20)
      .frame(maxWidth: 720)
      PagedFeedView(feed: tags, emptyMessage: "暂无热门标签。", loadPage: session.client.trendingTags) {
        items in
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 138), spacing: 12)], spacing: 12) {
          ForEach(items) { item in
            NavigationLink {
              if tags == .illustration {
                ArtworkFeedView(feed: .search(item.name), emptyMessage: "没有相关作品。")
                  .navigationTitle(item.name)
              } else {
                NovelFeedView(feed: .search(item.name), emptyMessage: "没有相关小说。")
                  .navigationTitle(item.name)
              }
            } label: {
              VStack(alignment: .leading, spacing: 6) {
                if let cover = item.cover {
                  Color.clear
                    .aspectRatio(1.4, contentMode: .fit)
                    .overlay {
                      PixivImage(url: cover, maxPixels: 420, label: item.name, contentMode: .fill)
                    }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                }
                Text(item.name).font(.headline).lineLimit(2)
                if let translation = item.translation, translation != item.name {
                  Text(translation).font(.subheadline).lineLimit(2).foregroundStyle(
                    ShaftTheme.muted)
                }
              }
              .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
              .padding(12)
              .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 22))
            }
            .buttonStyle(.plain)
          }
        }
      }
    }
  }

  private var featuredArticles: some View {
    Group {
      Picker("特辑类型", selection: $spotlight) {
        Text("插画").tag(ArtworkCategory.illustration)
        Text("漫画").tag(ArtworkCategory.manga)
      }
      .pickerStyle(.segmented)
      .frame(minHeight: 48)
      .padding(.horizontal, 20)
      .frame(maxWidth: 720)
      PagedFeedView(feed: spotlight, emptyMessage: "暂无特辑。", loadPage: session.client.spotlight) {
        items in
        LazyVStack(spacing: 12) {
          ForEach(items) { article in
            Button {
              reading = article
            } label: {
              VStack(alignment: .leading, spacing: 8) {
                if let image = article.image {
                  Color.clear
                    .aspectRatio(2.0, contentMode: .fit)
                    .overlay {
                      PixivImage(
                        url: image, maxPixels: 960, label: article.title, contentMode: .fill)
                    }
                    .clipped()
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                }
                Text(article.title.plainPixivCaption)
                  .font(ShaftTheme.title(17, relativeTo: .headline))
                if let date = article.date, date.count >= 10 {
                  Text(String(date.prefix(10))).font(.footnote).foregroundStyle(ShaftTheme.muted)
                }
              }
              .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
              .padding(14)
              .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 22))
            }
            .buttonStyle(.plain)
          }
        }
      }
    }
  }
}

struct ServiceBrowser: UIViewControllerRepresentable {
  let url: URL
  let close: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(close: close) }

  func makeUIViewController(context: Context) -> SFSafariViewController {
    let controller = SFSafariViewController(url: url)
    controller.delegate = context.coordinator
    return controller
  }

  func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}

  final class Coordinator: NSObject, SFSafariViewControllerDelegate {
    let close: () -> Void
    init(close: @escaping () -> Void) { self.close = close }

    func safariViewControllerDidFinish(_ controller: SFSafariViewController) { close() }
  }
}
