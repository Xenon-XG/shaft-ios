import PixShaftCore
import SwiftUI

struct DiscoverView: View {
  @Environment(SessionStore.self) private var session

  var body: some View {
    ArtworkFeedView(
      feed: .recommendations,
      emptyMessage: "暂时没有推荐作品。"
    )
    .navigationTitle(session.user == nil ? "发现" : "为你推荐")
  }
}

struct RankingsView: View {
  @State private var mode = Ranking.daily

  var body: some View {
    VStack(spacing: 0) {
      Picker("排行周期", selection: $mode) {
        Text("日榜").tag(Ranking.daily)
        Text("周榜").tag(Ranking.weekly)
        Text("月榜").tag(Ranking.monthly)
      }
      .pickerStyle(.segmented)
      .frame(minHeight: 48)
      .padding(.horizontal, 20)
      .frame(maxWidth: 720)

      ArtworkFeedView(feed: .ranking(mode), emptyMessage: "这个榜单暂时没有作品。")
    }
    .background(ShaftTheme.background)
    .navigationTitle("排行榜")
  }
}

struct SearchView: View {
  @State private var text = ""
  @State private var keyword = ""
  @State private var route: ArtworkRoute?

  var body: some View {
    Group {
      if keyword.isEmpty {
        ShaftStatus(
          title: "搜索作品", icon: "magnifyingglass",
          message: "输入标签、关键词、作品 ID 或 Pixiv 作品链接。"
        )
        .frame(maxHeight: .infinity)
      } else {
        ArtworkFeedView(feed: .search(keyword), emptyMessage: "没有匹配的作品。")
      }
    }
    .background(ShaftTheme.background)
    .navigationTitle("搜索")
    .searchable(text: $text, prompt: "标签、关键词或作品 ID")
    .onSubmit(of: .search) {
      let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
      if let id = Artwork.id(from: value) {
        route = .id(id)
      } else {
        keyword = value
      }
    }
    .onChange(of: text) { _, value in
      if value.isEmpty { keyword = "" }
    }
    .navigationDestination(item: $route) { route in
      if case .id(let id) = route { ArtworkDetailView(id: id, initial: nil) }
    }
  }
}

struct ArtworkFeedView: View {
  @Environment(SessionStore.self) private var session
  let feed: ArtworkFeed
  let emptyMessage: String
  var contentRevision: Int = 0

  var body: some View {
    PagedFeedView(
      feed: feed, emptyMessage: emptyMessage, contentRevision: contentRevision,
      loadPage: session.client.feed
    ) { items in
      ArtworkGrid(artworks: items)
    }
  }
}

struct PagedFeedView<Source: Hashable, Item: Identifiable & Sendable, Content: View>: View {
  @Environment(SessionStore.self) private var session
  let feed: Source
  let emptyMessage: String
  var contentRevision: Int = 0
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
              Task { await model.load(feed, session: session, using: loadPage) }
            }
            .frame(minHeight: 300)
          } else {
            ShaftStatus(title: emptyMessage, icon: "photo.on.rectangle")
              .frame(minHeight: 300)
          }
        } else {
          if let error = model.error {
            ShaftStatus(title: "刷新失败", icon: "arrow.clockwise", message: error) {
              Task { await model.load(feed, session: session, using: loadPage) }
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
            Task { await model.loadMore(feed, session: session, using: loadPage) }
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
    .refreshable { await model.load(feed, session: session, using: loadPage) }
    .task(id: FeedIdentity(feed: feed, session: session.revision, content: contentRevision)) {
      await model.load(feed, session: session, using: loadPage)
    }
  }
}

struct ArtworkGrid: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  let artworks: [Artwork]

  var body: some View {
    let columns = [
      GridItem(
        .adaptive(minimum: typeSize.isAccessibilitySize ? 240 : 128),
        spacing: 12, alignment: .top)
    ]
    LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
      ForEach(artworks) { artwork in
        NavigationLink(value: ArtworkRoute.artwork(artwork)) {
          ArtworkCard(artwork: artwork)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("artwork-\(artwork.id)")
      }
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
