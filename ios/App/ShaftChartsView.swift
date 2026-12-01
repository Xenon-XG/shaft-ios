import PixShaftCore
import SwiftUI

struct ShaftChartsView: View {
  @Environment(AppPreferences.self) private var preferences
  @AppStorage("shaftChartsEndpoint.v1") private var endpoint = ""
  @State private var endpointDraft = ""
  @State private var query: ShaftChartQuery
  @State private var filterDraft = ShaftChartQuery()
  @State private var showingEndpoint = false
  @State private var showingFilters = false

  init(query: ShaftChartQuery = ShaftChartQuery()) {
    _query = State(initialValue: query)
  }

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
              case .artist(let item): !filter.artists.contains(item.id)
              case .series(_, _, let creatorID, _, _):
                creatorID.map { !filter.artists.contains($0) } ?? true
              }
            }
          }
        ) { entries in
          LazyVStack(spacing: 8) {
            ForEach(entries) { entry in
              ShaftChartRow(entry: entry, chart: query.chart)
            }
          }
        }
        .id(endpoint)
      } else {
        ShaftStatus(
          title: "设置榜单服务", icon: "chart.bar.xaxis",
          message: "填写兼容 Shaft API V2 的 HTTPS 地址后，可浏览收藏、浏览量、趋势、壁纸、画师和系列榜单。"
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
    .onChange(of: query.chart) { _, chart in
      if chart == .series && query.content == .illustration { query.content = .manga }
    }
  }

  private var controls: some View {
    VStack(spacing: 5) {
      HStack {
        Picker("榜单", selection: $query.chart) {
          Text("收藏").tag(ShaftChartQuery.Chart.bookmarks)
          Text("浏览量").tag(ShaftChartQuery.Chart.views)
          Text("趋势").tag(ShaftChartQuery.Chart.trending)
          Text("实时热榜").tag(ShaftChartQuery.Chart.recent)
          Text("壁纸").tag(ShaftChartQuery.Chart.wallpaper)
          Text("画师").tag(ShaftChartQuery.Chart.artists)
          Text("人气画师").tag(ShaftChartQuery.Chart.trendingArtists)
          Text("系列").tag(ShaftChartQuery.Chart.series)
        }
        .pickerStyle(.menu)
        Spacer()
      }
      if query.chart != .wallpaper && query.chart != .artists && query.chart != .trendingArtists {
        Picker("作品类型", selection: $query.content) {
          if query.chart != .series {
            Text("插画").tag(ShaftChartQuery.Content.illustration)
          }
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
      case .trending, .trendingArtists:
        Picker("趋势周期", selection: $query.window) {
          Text("日").tag(Ranking.daily)
          Text("周").tag(Ranking.weekly)
          Text("月").tag(Ranking.monthly)
        }
        .pickerStyle(.segmented)
      case .recent:
        Picker("实时热榜周期", selection: $query.recentWindow) {
          Text("实时").tag(nil as Ranking?)
          Text("日").tag(Ranking.daily as Ranking?)
          Text("周").tag(Ranking.weekly as Ranking?)
          Text("月").tag(Ranking.monthly as Ranking?)
        }
        .pickerStyle(.segmented)
      case .wallpaper:
        Picker("壁纸类型", selection: $query.wallpaper) {
          Text("手机").tag(ShaftChartQuery.Wallpaper.phone)
          Text("桌面").tag(ShaftChartQuery.Wallpaper.desktop)
        }
        .pickerStyle(.segmented)
      case .artists:
        Picker("画师排序", selection: $query.artistSort) {
          Text("总收藏").tag(ShaftChartQuery.ArtistSort.total)
          Text("平均收藏").tag(ShaftChartQuery.ArtistSort.average)
        }
        .pickerStyle(.segmented)
      case .views, .series:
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
        if let charts = ShaftCharts(endpoint: endpoint) {
          NavigationLink("按年份选择") {
            ShaftChartPeriodsView(
              charts: charts, period: .years, content: filterDraft.content, selection: $filterDraft.year)
          }
          NavigationLink("按月份选择") {
            ShaftChartPeriodsView(
              charts: charts, period: .months, content: filterDraft.content, selection: $filterDraft.month)
          }
          NavigationLink("选择热门标签") {
            ShaftChartTagsView(
              charts: charts, content: filterDraft.content, selection: $filterDraft.tag)
          }
        }
        TextField("作品标题或画师名", text: $filterDraft.keyword)
        if filterDraft.content == .novel {
          Picker("小说篇幅", selection: $filterDraft.novelLength) {
            Text("不限").tag(ShaftChartQuery.NovelLength.all)
            Text("短篇").tag(ShaftChartQuery.NovelLength.short)
            Text("中篇").tag(ShaftChartQuery.NovelLength.medium)
            Text("长篇").tag(ShaftChartQuery.NovelLength.long)
          }
        } else {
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

struct ShaftDiscoveryView: View {
  @AppStorage("shaftChartsEndpoint.v1") private var endpoint = ""

  var body: some View {
    if let charts = ShaftCharts(endpoint: endpoint) {
      ShaftDiscoveryShelves(charts: charts).id(endpoint)
    } else {
      VStack(spacing: 12) {
        ShaftStatus(
          title: "设置 Shaft 榜单服务", icon: "server.rack",
          message: "连接兼容的 HTTPS 服务后即可浏览站长推荐和实时热榜。")
        NavigationLink("设置榜单服务") { ShaftChartsView() }
          .frame(minHeight: 44)
      }
      .padding(20)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

private struct ShaftDiscoveryShelves: View {
  @Environment(AppPreferences.self) private var preferences
  let charts: ShaftCharts
  @State private var snapshot: ShaftDiscovery?
  @State private var failure: String?
  @State private var loading = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        if let failure {
          ShaftStatus(title: "Shaft 发现加载失败", icon: "wifi.exclamationmark", message: failure) {
            Task { await load() }
          }
        } else if snapshot == nil {
          ProgressView("加载 Shaft 推荐…").frame(maxWidth: .infinity, minHeight: 200)
        }
        if let snapshot {
          shelf("站长推荐", artworks: snapshot.recommended, chart: .trending)
          shelf("实时热榜", artworks: snapshot.recent, chart: .recent)
        }
      }
      .padding(20)
      .frame(maxWidth: 720, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
    .task { await load() }
    .refreshable { await load() }
  }

  private func shelf(
    _ title: String, artworks: [Artwork], chart: ShaftChartQuery.Chart
  ) -> some View {
    let works = Array(artworks.lazy.filter { preferences.filter.allows($0) }.prefix(6))
    var query = ShaftChartQuery()
    query.chart = chart
    return VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(title).font(.headline).accessibilityAddTraits(.isHeader)
        Spacer()
        NavigationLink {
          ShaftChartsView(query: query)
        } label: {
          Text("查看全部").frame(minHeight: 44)
        }
        .accessibilityLabel("查看全部\(title)")
      }
      if works.isEmpty {
        Text("暂无符合筛选条件的作品。").font(.subheadline).foregroundStyle(.secondary)
      } else {
        ArtworkGrid(artworks: works)
      }
    }
  }

  private func load() async {
    guard !loading else { return }
    loading = true
    failure = nil
    defer { loading = false }
    do {
      let loaded = try await charts.discover()
      try Task.checkCancellation()
      snapshot = loaded
    } catch {
      if !Task.isCancelled { failure = error.localizedDescription }
    }
  }
}

private struct ShaftChartRow: View {
  @Environment(\.openWorkInSplitPane) private var openWork
  let entry: ShaftChartEntry
  let chart: ShaftChartQuery.Chart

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
      case .artist(let artist):
        NavigationLink(value: ArtistRoute(id: artist.id, name: artist.name)) {
          row(title: artist.name, creator: artist.handle ?? "", cover: artist.avatar)
        }
      case .series(let series, let kind, let creatorID, let cover, let creator):
        NavigationLink(value: SeriesRoute(kind: kind, series: series, creatorID: creatorID)) {
          row(title: series.title, creator: creator, cover: cover)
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
      Label(entry.count.formatted(), systemImage: metricIcon)
        .font(.footnote.monospacedDigit())
        .foregroundStyle(.secondary)
        .accessibilityLabel("\(metric) \(entry.count.formatted())")
    }
    .padding(10)
    .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 18))
    .contentShape(Rectangle())
  }

  private var metricIcon: String {
    switch chart {
    case .views: "eye"
    case .trendingArtists: "person.badge.plus"
    default: "bookmark"
    }
  }

  private var metric: String {
    switch chart {
    case .views: "浏览次数"
    case .trendingArtists: "新增关注次数"
    default: "收藏数"
    }
  }
}

private struct ShaftChartPeriodsView: View {
  @Environment(\.dismiss) private var dismiss
  let charts: ShaftCharts
  let period: ShaftChartPeriod
  let content: ShaftChartQuery.Content
  @Binding var selection: String
  @State private var options: [ShaftChartPeriodBucket]?
  @State private var failure: String?
  @State private var retry = 0

  var body: some View {
    List {
      Button("不限") { choose("") }
      if let options {
        if options.isEmpty {
          ContentUnavailableView("服务暂未提供此目录", systemImage: "calendar")
        }
        ForEach(options) { entry in
          Button {
            choose(entry.id)
          } label: {
            HStack {
              Text(entry.id)
              Spacer()
              Text(entry.count.formatted()).foregroundStyle(.secondary)
              if entry.id == selection { Image(systemName: "checkmark") }
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(entry.id == selection ? .isSelected : [])
        }
      } else if let failure {
        ShaftStatus(title: "目录加载失败", icon: "calendar", message: failure) { retry += 1 }
      } else {
        ProgressView("加载目录…")
      }
    }
    .navigationTitle(period == .years ? "创作年份" : "创作月份")
    .navigationBarTitleDisplayMode(.inline)
    .task(id: retry) {
      failure = nil
      do {
        let loaded = try await charts.periods(period, content: content)
        try Task.checkCancellation()
        options = loaded
      } catch {
        if !Task.isCancelled { failure = error.localizedDescription }
      }
    }
  }

  private func choose(_ value: String) {
    selection = value
    dismiss()
  }
}

private struct ShaftChartTagsView: View {
  @Environment(\.dismiss) private var dismiss
  let charts: ShaftCharts
  let content: ShaftChartQuery.Content
  @Binding var selection: String
  @State private var input = ""
  @State private var keyword = ""

  var body: some View {
    PagedFeedView(
      feed: keyword, emptyMessage: "没有符合条件的标签。", usesAccount: false,
      loadPage: { query, cursor, _ in try await charts.tags(content, keyword: query, cursor: cursor)
      }
    ) { tags in
      LazyVStack(alignment: .leading, spacing: 4) {
        ForEach(tags) { tag in
          Button {
            selection = tag.tag
            dismiss()
          } label: {
            HStack(spacing: 12) {
              Text(tag.translated ?? tag.tag)
              Spacer()
              if let count = tag.count { Text(count.formatted()).foregroundStyle(.secondary) }
            }
            .frame(minHeight: 48)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
      }
    }
    .searchable(text: $input, prompt: "标签原文或译名")
    .onSubmit(of: .search) { keyword = input.trimmingCharacters(in: .whitespacesAndNewlines) }
    .onChange(of: input) { _, value in if value.isEmpty { keyword = "" } }
    .navigationTitle("扩展榜单标签")
    .navigationBarTitleDisplayMode(.inline)
  }
}
