import PixShaftCore
import SwiftUI

struct SeriesRoute: Hashable {
  let kind: SeriesKind
  let series: WorkSeries
  var creatorID: Int64?
}

struct SeriesView: View {
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  let route: SeriesRoute
  @State private var overview: SeriesOverview?
  @State private var latestID: Int64?
  @State private var watchOverride: Bool?
  @State private var updating = false
  @State private var actionError: String?

  var body: some View {
    Group {
      if session.user == nil {
        ShaftSignInPrompt(title: "登录后查看系列", icon: "rectangle.stack")
          .frame(maxHeight: .infinity)
      } else {
        VStack(spacing: 0) {
          seriesHeader
          seriesEpisodes
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(ShaftTheme.background)
    .navigationTitle(route.series.title)
    .toolbar {
      if let url = route.series.pixivURL(
        for: route.kind, creatorID: overview?.creatorID ?? route.creatorID)
      {
        ToolbarItem(placement: .topBarTrailing) {
          ShareLink(item: url) {
            Label("分享系列", systemImage: "square.and.arrow.up")
          }
        }
      }
    }
    .onChange(of: session.revision) { _, _ in
      overview = nil
      latestID = nil
      watchOverride = nil
    }
    .alert(
      "追更操作失败",
      isPresented: Binding(
        get: { actionError != nil }, set: { if !$0 { actionError = nil } }
      )
    ) {
      Button("好", role: .cancel) { actionError = nil }
    } message: {
      Text(actionError ?? "")
    }
  }

  @ViewBuilder
  private var seriesHeader: some View {
    if let overview {
      VStack(alignment: .leading, spacing: 8) {
        if !overview.creator.isEmpty {
          Text(overview.creator).font(.subheadline)
        }
        if let count = overview.episodeCount {
          let status = overview.is_concluded.map { $0 ? "已完结 · " : "连载中 · " } ?? ""
          Text("\(status)\(count) 篇")
            .font(.footnote)
            .foregroundStyle(ShaftTheme.muted)
        }
        if !overview.description.isEmpty {
          Text(overview.description.plainPixivCaption)
            .font(.subheadline)
            .foregroundStyle(ShaftTheme.muted)
            .lineLimit(3)
        }
        actions
      }
      .padding(.horizontal, 20)
      .padding(.vertical, 10)
      .frame(maxWidth: 720, alignment: .leading)
    }
  }

  private var actions: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 16) { actionButtons }
      VStack(alignment: .leading, spacing: 6) { actionButtons }
    }
  }

  @ViewBuilder
  private var actionButtons: some View {
    if let watching = watchOverride ?? overview?.watchlist_added {
      Button {
        Task { await setWatching(!watching) }
      } label: {
        Label(watching ? "取消追更" : "追更", systemImage: watching ? "bell.slash" : "bell")
      }
      .buttonStyle(ShaftPrimaryButton())
      .disabled(updating)
    }
    if let latestID {
      LatestEpisodeLink(kind: route.kind, id: latestID)
    }
  }

  @ViewBuilder
  private var seriesEpisodes: some View {
    switch route.kind {
    case .manga:
      PagedFeedView(
        feed: route.series, emptyMessage: "该系列暂时没有漫画章节。",
        contentRevision: preferences.filterRevision,
        loadPage: { series, cursor, access in
          let revision = session.revision
          let batch = try await session.client.mangaSeries(series, cursor: cursor, access: access)
          if cursor == nil, !Task.isCancelled, session.revision == revision {
            overview = batch.overview
            latestID = batch.latestID
          }
          return batch.episodes.filtering { preferences.filter.allows($0) }
        }
      ) { episodes in
        ArtworkGrid(artworks: episodes)
      }
    case .novel:
      PagedFeedView(
        feed: route.series, emptyMessage: "该系列暂时没有小说章节。",
        contentRevision: preferences.filterRevision,
        loadPage: { series, cursor, access in
          let revision = session.revision
          let batch = try await session.client.novelSeries(series, cursor: cursor, access: access)
          if cursor == nil, !Task.isCancelled, session.revision == revision {
            overview = batch.overview
            latestID = batch.latestID
          }
          return batch.episodes.filtering { preferences.filter.allows($0) }
        }
      ) { episodes in
        NovelList(novels: episodes)
      }
    }
  }

  private func setWatching(_ enabled: Bool) async {
    guard !updating else { return }
    let revision = session.revision
    updating = true
    defer { updating = false }
    do {
      try await session.setWatching(enabled, series: route.series, kind: route.kind)
      if session.revision == revision { watchOverride = enabled }
    } catch {
      if session.revision == revision { actionError = error.localizedDescription }
    }
  }
}

struct WatchlistView: View {
  @Environment(SessionStore.self) private var session
  @State private var kind = SeriesKind.manga

  var body: some View {
    VStack(spacing: 0) {
      if session.user != nil {
        Picker("追更类型", selection: $kind) {
          Text("漫画").tag(SeriesKind.manga)
          Text("小说").tag(SeriesKind.novel)
        }
        .pickerStyle(.segmented)
        .frame(minHeight: 48)
        .padding(.horizontal, 20)
        .frame(maxWidth: 720)
        PagedFeedView(
          feed: kind, emptyMessage: "还没有追更的系列。",
          contentRevision: session.seriesRevision, loadPage: session.client.watchlist
        ) { entries in
          LazyVStack(spacing: 12) {
            ForEach(entries) { entry in
              WatchlistCard(entry: entry, kind: kind)
            }
          }
        }
      } else {
        ShaftSignInPrompt(title: "登录后查看追更", icon: "bell")
          .frame(maxHeight: .infinity)
      }
    }
    .background(ShaftTheme.background)
    .navigationTitle("追更")
  }
}

private struct WatchlistCard: View {
  let entry: TrackedSeries
  let kind: SeriesKind

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let series = entry.descriptor {
        NavigationLink(value: SeriesRoute(kind: kind, series: series, creatorID: entry.creatorID)) {
          HStack(alignment: .top, spacing: 14) {
            if let cover = entry.cover {
              PixivImage(url: cover, maxPixels: 380, label: series.title, contentMode: .fill)
                .frame(width: 62, height: 84)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 4) {
              Text(series.title).font(ShaftTheme.title(16, relativeTo: .headline))
              if !entry.creator.isEmpty {
                Text(entry.creator).font(.subheadline).foregroundStyle(ShaftTheme.muted)
              }
              if let timestamp = entry.last_published_content_datetime, timestamp.count >= 10 {
                Text("更新于 \(String(timestamp.prefix(10)))")
                  .font(.footnote)
                  .foregroundStyle(ShaftTheme.muted)
              }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
          }
          .frame(minHeight: 48)
        }
        .buttonStyle(.plain)
        if let latestID = entry.latest_content_id, latestID > 0 {
          LatestEpisodeLink(kind: kind, id: latestID)
        }
      } else {
        Text(entry.mask_text ?? "这个系列暂不可用。")
          .foregroundStyle(ShaftTheme.muted)
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 22))
  }
}

private struct LatestEpisodeLink: View {
  let kind: SeriesKind
  let id: Int64

  var body: some View {
    switch kind {
    case .manga:
      NavigationLink(value: ArtworkRoute.id(id)) { label }
    case .novel:
      NavigationLink(value: NovelRoute.id(id)) { label }
    }
  }

  private var label: some View {
    Label("最新一篇", systemImage: "arrow.forward")
      .frame(minHeight: 48)
  }
}
