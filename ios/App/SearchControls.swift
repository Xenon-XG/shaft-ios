import PixShaftCore
import SwiftUI
struct SearchPinButton: View {
  @Environment(SearchLibrary.self) private var history
  @Environment(SessionStore.self) private var session
  let keyword: String
  let scope: SearchScope
  let options: SearchOptions

  var body: some View {
    let terms = SearchTerms(keyword)
    let entries = history.entries(in: scope)
    let pinned = entries.first { $0.pinned && terms.matches($0.text) }
    let current = pinned ?? entries.first { $0.text == keyword }
    let same = pinned?.restoredOptions(in: scope, signedIn: session.user != nil) == options
    let title = pinned == nil ? "收藏此搜索和筛选" : same ? "取消收藏此搜索" : "更新已收藏的筛选"
    Button {
      guard let current else { return }
      if same { history.togglePin(current, in: scope) }
      else { history.savePreset(current.text, options: options, in: scope) }
    } label: {
      Label(title, systemImage: pinned == nil ? "pin" : same ? "pin.fill" : "pin.circle")
        .labelStyle(.iconOnly)
        .frame(width: 44, height: 44)
    }
    .disabled(current == nil)
    .accessibilityAddTraits(same ? .isSelected : [])
    .accessibilityIdentifier("search.pinQuery")
    .contextMenu {
      if let pinned, !same {
        Button("更新已收藏的筛选", systemImage: "pin.circle") {
          history.savePreset(pinned.text, options: options, in: scope)
        }
        Button("取消收藏此搜索", systemImage: "pin.slash") {
          history.togglePin(pinned, in: scope)
        }
      }
    }
    .onChange(of: options) { _, newValue in
      // Pinning from the separate history sheet should save the last
      // applied filters, not the options from the first submission.
      if let current, !current.pinned {
        history.record(current.text, in: scope, options: newValue)
      }
    }
  }
}

struct SearchFiltersButton: View {
  @Binding var options: SearchOptions
  let keyword: String
  var novel = false
  var showsTitle = false
  var plainTitle: String?
  @State private var showFilters = false

  var body: some View {
    let active = options != SearchOptions()
    Button {
      showFilters = true
    } label: {
      Label(
        plainTitle ?? (active && showsTitle ? "筛选已启用" : "搜索筛选"),
        systemImage: active ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
        .modifier(SearchFilterLabelStyle(showsTitle: showsTitle))
        .frame(minWidth: 44, minHeight: 44)
    }
    .accessibilityValue(active ? "已启用筛选" : "默认筛选")
    .accessibilityIdentifier("search.filters")
    .contextMenu {
      if active {
        Button("重置筛选", systemImage: "arrow.counterclockwise") { options = SearchOptions() }
      }
    }
    .sheet(isPresented: $showFilters) {
      SearchFiltersSheet(options: $options, keyword: keyword, novel: novel)
    }
  }
}

private struct SearchFilterLabelStyle: ViewModifier {
  let showsTitle: Bool

  func body(content: Content) -> some View {
    if showsTitle {
      content.labelStyle(.titleAndIcon)
    } else {
      content.labelStyle(.iconOnly)
    }
  }
}

struct SearchQuickFilters: View {
  @Environment(SessionStore.self) private var session
  @Environment(\.dynamicTypeSize) private var typeSize
  @Binding var options: SearchOptions
  let keyword: String
  var novel = false

  var body: some View {
    let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
      : AnyLayout(HStackLayout(spacing: 12))
    layout {
      SearchFiltersButton(options: $options, keyword: keyword, novel: novel, showsTitle: true)
        .buttonStyle(.bordered)
      Menu {
        Picker("排序", selection: $options.sort) {
          Text("最新优先").tag(SearchOptions.Sort.newest)
          Text("最早优先").tag(SearchOptions.Sort.oldest)
          if session.user != nil {
            Text("人气预览").tag(SearchOptions.Sort.popularPreview)
            Text("人气（Pixiv 会员）").tag(SearchOptions.Sort.popular)
            if !novel {
              Text("男性用户人气（Pixiv 会员）").tag(SearchOptions.Sort.popularMale)
              Text("女性用户人气（Pixiv 会员）").tag(SearchOptions.Sort.popularFemale)
            }
          }
        }
      } label: {
        Label(sortTitle, systemImage: "arrow.up.arrow.down")
          .labelStyle(.titleAndIcon)
          .frame(minHeight: 44)
      }
      .accessibilityIdentifier("search.quickSort")
      if !keyword.isEmpty {
        SearchPinButton(keyword: keyword, scope: novel ? .novel : .artwork, options: options)
      }
    }
    .font(.subheadline.weight(.medium))
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private var sortTitle: String {
    switch options.sort {
    case .newest: "最新优先"
    case .oldest: "最早优先"
    case .popularPreview: "人气预览"
    case .popular: "人气优先"
    case .popularMale: "男性用户人气"
    case .popularFemale: "女性用户人气"
    }
  }
}

private struct SearchFiltersSheet: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  @Binding private var options: SearchOptions
  let keyword: String
  let novel: Bool
  @State private var draft: SearchOptions
  @State private var startDate: Date
  @State private var endDate: Date
  @State private var hasStart: Bool
  @State private var hasEnd: Bool
  @State private var facets: SearchFacets?
  @State private var choosingPeriod = false

  init(options: Binding<SearchOptions>, keyword: String, novel: Bool) {
    _options = options
    self.keyword = keyword
    self.novel = novel
    let current = options.wrappedValue
    _draft = State(initialValue: current)
    _startDate = State(initialValue: current.startDate.flatMap(Self.date) ?? .now)
    _endDate = State(initialValue: current.endDate.flatMap(Self.date) ?? .now)
    _hasStart = State(initialValue: current.startDate != nil)
    _hasEnd = State(initialValue: current.endDate != nil)
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("排序和匹配") {
          Picker("排序", selection: $draft.sort) {
            Text("最新优先").tag(SearchOptions.Sort.newest)
            Text("最早优先").tag(SearchOptions.Sort.oldest)
            if session.user != nil {
              Text("人气预览").tag(SearchOptions.Sort.popularPreview)
              Text("人气（Pixiv 会员）").tag(SearchOptions.Sort.popular)
              if !novel {
                Text("男性用户人气（Pixiv 会员）").tag(SearchOptions.Sort.popularMale)
                Text("女性用户人气（Pixiv 会员）").tag(SearchOptions.Sort.popularFemale)
              }
            }
          }
          Picker("匹配方式", selection: $draft.match) {
            Text("标签部分匹配").tag(SearchOptions.Match.partialTag)
            Text("标签完全匹配").tag(SearchOptions.Match.exactTag)
            if novel {
              Text("正文").tag(SearchOptions.Match.novelText)
              if session.user != nil { Text("关键词").tag(SearchOptions.Match.novelKeyword) }
            } else {
              Text("标题和简介").tag(SearchOptions.Match.titleAndCaption)
            }
          }
        }
        Section("投稿期间") {
          quickPeriodButton
          Toggle("指定起始日期", isOn: $hasStart)
          if hasStart {
            DatePicker(
              "起始日期", selection: $startDate, in: ...Date.now, displayedComponents: .date)
          }
          Toggle("指定结束日期", isOn: $hasEnd)
          if hasEnd {
            DatePicker("结束日期", selection: $endDate, in: ...Date.now, displayedComponents: .date)
          }
          if !datesValid {
            Label("结束日期须晚于或等于起始日期", systemImage: "exclamationmark.circle")
              .font(.footnote).foregroundStyle(.red)
          }
        }
        Section("收藏数") {
          RangeFields(bounds: $draft.bookmarks)
          Picker("收藏量标签", selection: $draft.bookmarkTagMinimum) {
            Text("不限").tag(nil as Int?)
            ForEach(SearchOptions.bookmarkTagPresets, id: \.self) { minimum in
              Text(verbatim: "\(minimum)users入り").tag(Optional(minimum))
                .accessibilityIdentifier("search.filters.bookmarks.\(minimum)")
            }
          }
          .accessibilityIdentifier("search.filters.bookmarkTag")
          Text("收藏量标签按作品标签搜索，不等于实时收藏数。")
            .font(.footnote).foregroundStyle(.secondary)
          if session.user != nil {
            Toggle("隐藏已收藏作品", isOn: $draft.hideBookmarked)
          }
        }
        if novel { novelFilters } else { artworkFilters }
        if let facets, !facets.languages.isEmpty {
          Section {
            Picker("语言", selection: $draft.language) {
              Text("不限").tag(nil as String?)
              ForEach(facets.languages) { language in
                Text(language.name).tag(Optional(language.code))
              }
            }
          }
        }
        Section("内容") {
          if !novel, preferences.showsRestrictedRanking, session.user != nil {
            Picker("年龄分级", selection: Binding(
              get: { draft.rating ?? .safeOnly },
              set: { draft.rating = $0 == .safeOnly ? nil : $0 }
            )) {
              Text("仅全年龄").tag(SearchOptions.Rating.safeOnly)
              Text("包含 R-18").tag(SearchOptions.Rating.includeR18)
              Text("仅 R-18").tag(SearchOptions.Rating.r18Only)
            }
            .accessibilityIdentifier("search.filters.rating")
            Text("仅显示 Pixiv 允许当前账号查看的作品。")
              .font(.footnote).foregroundStyle(.secondary)
          }
          Picker("AI 作品", selection: $draft.aiVisibility) {
            Text("跟随设置").tag(nil as ContentFilter.AIVisibility?)
            Text("不限").tag(Optional(ContentFilter.AIVisibility.all))
            Text("隐藏 AI").tag(Optional(ContentFilter.AIVisibility.exclude))
            Text("仅显示 AI").tag(Optional(ContentFilter.AIVisibility.only))
          }
          if session.user != nil {
            Toggle("隐藏可能违反 Pixiv 方针的作品", isOn: $draft.hidePotentialViolations)
          }
        }
      }
      .scrollDismissesKeyboard(.interactively)
      .safeAreaInset(edge: .bottom, spacing: 0) { filterActions }
      .navigationTitle("搜索筛选")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消", systemImage: "xmark") { dismiss() }
            .labelStyle(.iconOnly)
            .accessibilityIdentifier("search.filters.cancel")
        }
      }
    }
    .task(id: session.revision) {
      facets = nil
      guard session.user != nil else { return }
      let loaded: SearchFacets? = try? await session.request { access in
        guard let access else { return nil }
        return try await session.client.searchFacets(keyword, novel: novel, access: access)
      }
      if !Task.isCancelled { facets = loaded }
    }
  }

  private var filterActions: some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 4))
      : AnyLayout(HStackLayout(spacing: 16))
    return layout {
      Button {
        draft = SearchOptions()
        hasStart = false
        hasEnd = false
        startDate = .now
        endDate = .now
      } label: {
        Label("重置", systemImage: "arrow.counterclockwise")
          .padding(.horizontal, 6).frame(minHeight: 44)
      }
      .disabled(effectiveOptions == SearchOptions())
      .accessibilityLabel("重置筛选")
      .accessibilityIdentifier("search.filters.reset")
      Button {
        options = effectiveOptions
        dismiss()
      } label: {
        Label("应用筛选", systemImage: "checkmark").frame(maxWidth: .infinity)
      }
      .buttonStyle(ShaftPrimaryButton())
      .disabled(!valid)
      .opacity(valid ? 1 : 0.5)
      .accessibilityIdentifier("search.filters.apply")
    }
    .padding(.horizontal, 20).padding(.vertical, 8)
    .background(.bar)
  }

  private var quickPeriodTitle: String {
    guard hasStart || hasEnd else { return "不限" }
    let calendar = Calendar.current
    guard hasStart && hasEnd, calendar.isDateInToday(endDate),
          let span = calendar.dateComponents(
            [.day], from: calendar.startOfDay(for: startDate), to: calendar.startOfDay(for: endDate)
          ).day, [7, 30, 180, 365].contains(span + 1)
    else { return "自定义" }
    return "最近 \(span + 1) 天"
  }

  // A Menu(title:) nested in Form advertised the entire cell to VoiceOver
  // but on iOS 26 only the 100 pt-wide glyph/label opened it. Use one native
  // button whose label, tappable rectangle and accessible frame coincide.
  private var quickPeriodButton: some View {
    Button { choosingPeriod = true } label: {
      HStack(spacing: 10) {
        Label("快捷期间", systemImage: "calendar")
        Spacer(minLength: 0)
        Text(quickPeriodTitle).foregroundStyle(.secondary)
        Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
          .accessibilityHidden(true)
      }
      .padding(.horizontal, 16)
      .padding(.vertical, 10)
      .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .listRowInsets(EdgeInsets())
    .accessibilityLabel("快捷期间")
    .accessibilityValue(quickPeriodTitle)
    .accessibilityIdentifier("search.filters.datePresets")
    .confirmationDialog("快捷期间", isPresented: $choosingPeriod, titleVisibility: .visible) {
      Button("不限") { hasStart = false; hasEnd = false }
      Button("最近 7 天") { setRecentDays(7) }
        .accessibilityIdentifier("search.filters.recentWeek")
      Button("最近 30 天") { setRecentDays(30) }
      Button("最近 180 天") { setRecentDays(180) }
      Button("最近 365 天") { setRecentDays(365) }
      Button("取消", role: .cancel) {}
    }
  }

  private func setRecentDays(_ days: Int) {
    let today = Calendar.current.startOfDay(for: .now)
    guard let first = Calendar.current.date(byAdding: .day, value: 1 - days, to: today) else { return }
    startDate = first
    endDate = today
    hasStart = true
    hasEnd = true
  }

  private var effectiveOptions: SearchOptions {
    var selection = draft
    selection.startDate = hasStart ? rankingDay(startDate) : nil
    selection.endDate = hasEnd ? rankingDay(endDate) : nil
    return selection
  }

  private var artworkFilters: some View {
    Section("图片") {
      Picker("作品类别", selection: $draft.media) {
        Text("全部").tag(nil as SearchOptions.Media?)
        Text("插画和动图").tag(Optional(SearchOptions.Media.illustrationsAndAnimations))
        Text("插画").tag(Optional(SearchOptions.Media.illustrations))
        Text("漫画").tag(Optional(SearchOptions.Media.manga))
        Text("动图").tag(Optional(SearchOptions.Media.animations))
      }
      if session.user != nil {
        Picker("画面比例", selection: $draft.shape) {
          Text("不限").tag(nil as SearchOptions.Shape?)
          Text("横向").tag(Optional(SearchOptions.Shape.landscape))
          Text("纵向").tag(Optional(SearchOptions.Shape.portrait))
          Text("正方形").tag(Optional(SearchOptions.Shape.square))
        }
        RangeFields(bounds: $draft.width, label: "宽度（像素）")
        RangeFields(bounds: $draft.height, label: "高度（像素）")
        if let facets, !facets.tools.isEmpty {
          Picker("绘画工具", selection: $draft.drawingTool) {
            Text("所有工具").tag(nil as String?)
            ForEach(facets.tools, id: \.self) { tool in
              Text(tool).tag(Optional(tool))
            }
          }
        }
      }
    }
  }

  private var novelFilters: some View {
    Section("小说正文") {
      Picker("长度单位", selection: $draft.lengthUnit) {
        Text("字数").tag(SearchOptions.Length.characters)
        Text("单词数").tag(SearchOptions.Length.words)
        Text("阅读时间（分钟）").tag(SearchOptions.Length.minutes)
      }
      RangeFields(bounds: $draft.length)
      Toggle("仅原创作品", isOn: $draft.originalOnly)
      Toggle("仅支持单词替换的作品", isOn: $draft.replaceableOnly)
      if let facets, !facets.genres.isEmpty {
        Picker("小说类型", selection: $draft.novelGenre) {
          Text("不限").tag(nil as Int?)
          ForEach(facets.genres) { genre in
            Text(genre.label).tag(Optional(genre.id))
          }
        }
      }
    }
  }

  private var datesValid: Bool {
    !hasStart || !hasEnd || rankingDay(startDate) <= rankingDay(endDate)
  }

  private var valid: Bool {
    datesValid && [draft.bookmarks, draft.width, draft.height, draft.length].allSatisfy(\.validSearchRange)
  }

  private static func date(_ value: String) -> Date? {
    let formatter = DateFormatter()
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = .current
    formatter.dateFormat = "yyyy-MM-dd"
    return formatter.date(from: value)
  }
}

private extension SearchOptions.Bounds {
  var validSearchRange: Bool {
    (minimum ?? 0) >= 0 && (minimum ?? 0) <= (maximum ?? Int.max)
  }
}

private struct RangeFields: View {
  @Binding var bounds: SearchOptions.Bounds
  var label: String? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if let label { Text(label).font(.subheadline) }
      HStack {
        valueField("最少", value: $bounds.minimum)
        Text("至").foregroundStyle(.secondary)
        valueField("最多", value: $bounds.maximum)
      }
      if !bounds.validSearchRange {
        Label("请输入非负数，最高值须不小于最低值", systemImage: "exclamationmark.circle")
          .font(.footnote).foregroundStyle(.red)
      }
    }
  }

  private func valueField(_ title: String, value: Binding<Int?>) -> some View {
    TextField(title, value: value, format: .number.grouping(.never))
      .keyboardType(.numberPad)
      .accessibilityLabel([label, title].compactMap { $0 }.joined(separator: " "))
  }
}

struct PixivSearchBar: ViewModifier {
  @Environment(SessionStore.self) private var session
  @Binding var text: String
  @Binding var searchPresented: Bool
  let prompt: String
  let submit: (String) -> Void
  var openID: ((PixivWorkLink) -> Void)?
  var recentQueries: [String] = []
  var selectRecent: ((String) -> Void)?
  var suggestsTags = true
  @State private var results: [TrendingTag] = []
  @State private var matchedRequest: Query?

  private struct Query: Hashable {
    let word: String
    let session: UUID
  }

  func body(content: Content) -> some View {
    let query = Query(
      word: text.trimmingCharacters(in: .whitespacesAndNewlines), session: session.revision)
    let input = PixivSearchInput(query.word)
    let terms = SearchTerms(query.word)
    let atWordBoundary = text.last?.isWhitespace == true
    content
      .searchable(text: $text, isPresented: $searchPresented, placement: .navigationBarDrawer(displayMode: .always), prompt: Text(prompt))
      .searchSuggestions {
        if let openID, case .id(let id) = input {
          Button("打开作品 \(query.word)", systemImage: "photo") {
            searchPresented = false
            openID(.artwork(id))
          }
          Button("打开画师 \(query.word)", systemImage: "paintbrush") {
            searchPresented = false
            openID(.artist(id))
          }
          Button("打开小说 \(query.word)", systemImage: "book") {
            searchPresented = false
            openID(.novel(id))
          }
        } else if let openID, case .work(let link) = input {
          Button("打开 Pixiv 链接", systemImage: "link") {
            searchPresented = false
            openID(link)
          }
          .accessibilityIdentifier("search.openPixivLink")
        } else {
          if let selectRecent {
            ForEach(Array(recentQueries.prefix(4)), id: \.self) { recent in
              Button {
                searchPresented = false
                selectRecent(recent)
              } label: {
                Label(recent, systemImage: "clock").frame(minHeight: 44)
              }
              .accessibilityLabel("再次搜索 \(recent)")
              .accessibilityIdentifier("search.focusedRecent.\(recent)")
            }
          }
          if query == matchedRequest && !atWordBoundary {
            ForEach(results.prefix(8)) { item in
              Button {
                let completed = terms.completing(with: item.name)
                text = completed
                submit(completed)
                searchPresented = false
              } label: {
                Label {
                  VStack(alignment: .leading, spacing: 2) {
                    Text(item.name).font(.body.weight(.medium)).foregroundStyle(.primary)
                    if let translation = item.translation, !translation.isEmpty, translation != item.name {
                      Text(translation).font(.subheadline).foregroundStyle(.secondary)
                    }
                  }
                } icon: {
                  Image(systemName: "number").foregroundStyle(.tint)
                }
                .frame(minHeight: 44)
              }
            }
          }
        }
      }
      .onSubmit(of: .search) {
        guard input != .empty else { return }
        searchPresented = false
        submit(text)
      }
      .task(id: query) {
        guard suggestsTags, session.user != nil, case .query = input, let prefix = terms.completionPrefix else { return }
        do {
          try await Task.sleep(for: .milliseconds(350))
          let tags = try await session.request { access in
            guard let access else { return [TrendingTag]() }
            return try await session.client.searchTags(prefix, access: access)
          }
          try Task.checkCancellation()
          results = tags
          matchedRequest = query
        } catch {}
      }
  }
}
