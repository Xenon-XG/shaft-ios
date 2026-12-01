import PixShaftCore
import SwiftUI

struct ShaftChartsView: View {
  @Environment(AppPreferences.self) private var preferences
  @AppStorage("shaftChartsEndpoint.v1") private var endpoint = ""
  @State private var endpointDraft = ""
  @State private var query = ShaftChartQuery()
  @State private var filterDraft = ShaftChartQuery()
  @State private var showingEndpoint = false
  @State private var showingFilters = false

  var body: some View {
    VStack(spacing: 0) {
      if let charts = ShaftCharts(endpoint: endpoint) {
        controls
        PagedFeedView(
          feed: query, emptyMessage: "该榜单暂时没有符合条件的作品。",
          contentRevision: preferences.filterRevision, usesAccount: false,
          loadPage: { query, cursor, _ in
            let batch = try await charts.feed(query, cursor: cursor)
            var filter = preferences.filter
            if query.chart == .bookmarks && query.content != .novel && query.aiVisibility != .all {
              filter.aiVisibility = query.aiVisibility
            }
            return batch.filtering { item in
              switch item.work {
              case .artwork(let item): filter.allows(item)
              case .novel(let item): filter.allows(item)
              }
            }
          }
        ) { entries in
          LazyVStack(spacing: 8) {
            ForEach(entries) { entry in
              ShaftChartRow(entry: entry, showsViews: query.chart == .views)
            }
          }
        }
        .id(endpoint)
      } else {
        ShaftStatus(
          title: "设置榜单服务", icon: "chart.bar.xaxis",
          message: "填写兼容 Shaft API V2 的 HTTPS 地址后，可浏览收藏、浏览量、趋势和壁纸榜单。"
        ) {
          configure()
        }
      }
    }
    .background(ShaftTheme.background)
    .navigationTitle("Shaft 扩展榜单")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button {
          configure()
        } label: {
          Label("榜单服务", systemImage: "server.rack")
        }
      }
    }
    .sheet(isPresented: $showingEndpoint) { endpointSettings }
    .sheet(isPresented: $showingFilters) { filterSettings }
  }

  private var controls: some View {
    VStack(spacing: 5) {
      HStack {
        Picker("榜单", selection: $query.chart) {
          Text("收藏").tag(ShaftChartQuery.Chart.bookmarks)
          Text("浏览量").tag(ShaftChartQuery.Chart.views)
          Text("趋势").tag(ShaftChartQuery.Chart.trending)
          Text("壁纸").tag(ShaftChartQuery.Chart.wallpaper)
        }
        .pickerStyle(.segmented)
      }
      if query.chart != .wallpaper {
        Picker("作品类型", selection: $query.content) {
          Text("插画").tag(ShaftChartQuery.Content.illustration)
          Text("漫画").tag(ShaftChartQuery.Content.manga)
          Text("小说").tag(ShaftChartQuery.Content.novel)
        }
        .pickerStyle(.segmented)
      }
      switch query.chart {
      case .bookmarks:
        Button {
          filterDraft = query
          showingFilters = true
        } label: {
          Label("筛选收藏榜", systemImage: "line.3.horizontal.decrease")
            .frame(minHeight: 44)
        }
      case .trending:
        Picker("趋势周期", selection: $query.window) {
          Text("日").tag(Ranking.daily)
          Text("周").tag(Ranking.weekly)
          Text("月").tag(Ranking.monthly)
        }
        .pickerStyle(.segmented)
      case .wallpaper:
        Picker("壁纸类型", selection: $query.wallpaper) {
          Text("手机").tag(ShaftChartQuery.Wallpaper.phone)
          Text("桌面").tag(ShaftChartQuery.Wallpaper.desktop)
        }
        .pickerStyle(.segmented)
      case .views:
        EmptyView()
      }
    }
    .padding(.horizontal, 20)
    .frame(maxWidth: 720)
  }

  private var endpointSettings: some View {
    NavigationStack {
      Form {
        TextField("榜单服务 HTTPS 地址", text: $endpointDraft)
          .textContentType(.URL)
          .keyboardType(.URL)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
      }
      .navigationTitle("榜单服务")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { showingEndpoint = false }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") {
            endpoint = endpointDraft.trimmingCharacters(in: .whitespacesAndNewlines)
            showingEndpoint = false
          }
          .disabled(!endpointDraft.isEmpty && ShaftCharts(endpoint: endpointDraft) == nil)
        }
      }
    }
  }

  private var filterSettings: some View {
    NavigationStack {
      Form {
        TextField("创作年份，例如 2025", text: $filterDraft.year).keyboardType(.numberPad)
        TextField("创作月份，例如 2025-02", text: $filterDraft.month)
        TextField("完整标签", text: $filterDraft.tag)
        TextField("作品标题或画师名", text: $filterDraft.keyword)
        if filterDraft.content != .novel {
          Picker("AI 作品", selection: $filterDraft.aiVisibility) {
            Text("不限").tag(ContentFilter.AIVisibility.all)
            Text("排除 AI").tag(ContentFilter.AIVisibility.exclude)
            Text("仅 AI").tag(ContentFilter.AIVisibility.only)
          }
        }
      }
      .navigationTitle("收藏榜筛选")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { showingFilters = false }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("应用") {
            filterDraft.tag = filterDraft.tag.trimmingCharacters(in: .whitespacesAndNewlines)
            filterDraft.keyword = filterDraft.keyword.trimmingCharacters(
              in: .whitespacesAndNewlines)
            query = filterDraft
            showingFilters = false
          }
          .disabled(!validDateFilters)
        }
      }
    }
  }

  private var validDateFilters: Bool {
    let year = filterDraft.year
    let month = filterDraft.month
    return (year.isEmpty || year.range(of: #"^[0-9]{4}$"#, options: .regularExpression) != nil)
      && (month.isEmpty
        || month.range(of: #"^[0-9]{4}-(0[1-9]|1[0-2])$"#, options: .regularExpression) != nil)
  }

  private func configure() {
    endpointDraft = endpoint
    showingEndpoint = true
  }
}

private struct ShaftChartRow: View {
  @Environment(\.openWorkInSplitPane) private var openWork
  let entry: ShaftChartEntry
  let showsViews: Bool

  var body: some View {
    Group {
      switch entry.work {
      case .artwork(let artwork):
        if let openWork {
          Button {
            openWork(.artwork(artwork))
          } label: {
            row(title: artwork.title, creator: artwork.creator, cover: artwork.thumbnail)
          }
        } else {
          NavigationLink(value: ArtworkRoute.artwork(artwork)) {
            row(title: artwork.title, creator: artwork.creator, cover: artwork.thumbnail)
          }
        }
      case .novel(let novel):
        if let openWork {
          Button {
            openWork(.novel(novel))
          } label: {
            row(title: novel.title, creator: novel.creator, cover: novel.cover)
          }
        } else {
          NavigationLink(value: NovelRoute.detail(novel)) {
            row(title: novel.title, creator: novel.creator, cover: novel.cover)
          }
        }
      }
    }
    .buttonStyle(.plain)
  }

  private func row(title: String, creator: String, cover: URL?) -> some View {
    HStack(spacing: 12) {
      PixivImage(url: cover, maxPixels: 180, label: "", contentMode: .fill)
        .frame(width: 64, height: 64)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.subheadline.weight(.semibold)).lineLimit(2)
        if !creator.isEmpty {
          Text(creator).font(.footnote).foregroundStyle(.secondary)
        }
      }
      Spacer()
      Label(entry.count.formatted(), systemImage: showsViews ? "eye" : "bookmark")
        .font(.footnote.monospacedDigit())
        .foregroundStyle(.secondary)
    }
    .padding(10)
    .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 18))
    .contentShape(Rectangle())
  }
}
