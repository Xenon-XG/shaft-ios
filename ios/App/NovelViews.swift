import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

enum NovelRoute: Hashable {
  case shelf
  case detail(Novel)
  case id(Int64)
  case reader(Novel)
  case marker(Novel, page: Int)
  case stored(NovelShelfEntry)
}

struct NovelsView: View {
  @Environment(SessionStore.self) private var session
  @Environment(SearchLibrary.self) private var history
  @Environment(NovelLibraryStore.self) private var books
  @AppStorage("recordBrowsingHistory.v1") private var recordsHistory = true
  @State private var section: Section = .recommended
  @State private var ranking = Ranking.daily
  @State private var rankingDate: Date?
  @State private var input = ""
  @State private var keyword = ""
  @State private var searchPresented = false
  @State private var options = SearchOptions()
  @State private var directID: Int64?
  @State private var invalidLink = false
  @State private var initialQuery: String?

  init(query: String? = nil, options: SearchOptions = SearchOptions()) {
    _initialQuery = State(initialValue: query)
    _options = State(initialValue: options)
  }

  private enum Section: String, CaseIterable {
    case recommended = "推荐"
    case latest = "最新"
    case ranking = "排行"
  }

  var body: some View {
    VStack(spacing: 0) {
      if !keyword.isEmpty {
        NovelFeedView(feed: .search(keyword, options: options), emptyMessage: "没有匹配的小说。") {
          SearchQuickFilters(options: $options, keyword: keyword, novel: true)
        }
      } else if session.user == nil {
        ScrollView {
          VStack(alignment: .leading, spacing: 18) {
            readingShelf
            BrowseSectionTitle(title: "Pixiv 小说")
            VStack(alignment: .leading, spacing: 14) {
              Text("搜索框可以直接查找公开小说。登录后还能浏览推荐、最新投稿和排行榜。")
                .font(.subheadline).foregroundStyle(ShaftTheme.muted)
              PixivSignInAction()
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 16))
          }
          .padding(20).frame(maxWidth: 720).frame(maxWidth: .infinity)
        }
      } else {
        BrowseSections(title: "小说来源", values: Section.allCases, selection: $section) { $0.rawValue }
          .padding(.horizontal, 20).frame(maxWidth: 720)
        if section == .ranking { RankingControls(mode: $ranking, date: $rankingDate) }
        NovelFeedView(feed: selectedFeed, emptyMessage: "这里暂时没有小说。") { readingShelf }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(ShaftTheme.background)
    .navigationTitle("小说")
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        if keyword.isEmpty { SearchFiltersButton(options: $options, keyword: keyword, novel: true) }
        SearchHistoryButton(scope: .novel, select: restore)
        if !keyword.isEmpty {
          NavigationLink(value: NovelRoute.shelf) { Label("本地书库", systemImage: "books.vertical") }
        }
      }
    }
    .modifier(
      PixivSearchBar(
        text: $input, searchPresented: $searchPresented,
        prompt: "标签、关键词、小说 ID 或链接", submit: submit,
        recentQueries: history.entries(in: .novel).filter {
          if case .query = PixivSearchInput($0.text) { !$0.pinned } else { false }
        }.map(\.text), selectRecent: restore)
    )
    .onChange(of: input) { _, value in
      if value.isEmpty, searchPresented { keyword = "" }
    }
    .onAppear {
      if let query = initialQuery {
        initialQuery = nil
        input = query
        submit(query)
      }
    }
    .navigationDestination(item: $directID) { id in
      NovelDetailView(id: id, initial: nil)
    }
    .alert("无法识别小说链接", isPresented: $invalidLink) {
      Button("好", role: .cancel) {}
    } message: {
      Text("请粘贴一条 Pixiv 小说链接，或直接输入小说 ID。")
    }
  }

  private var readingShelf: some View {
    VStack(alignment: .leading, spacing: 10) {
      if recordsHistory, let book = books.recentBook {
        NavigationLink(value: NovelRoute.stored(book)) {
          HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
              Label("继续阅读", systemImage: "bookmark.fill")
                .font(.subheadline.weight(.semibold)).foregroundStyle(.tint)
              Text(book.title).font(.title3.bold()).foregroundStyle(.primary)
              if !book.creator.isEmpty { Text(book.creator).font(.subheadline).foregroundStyle(ShaftTheme.muted) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Image(systemName: "arrow.right")
              .font(.body.bold()).foregroundStyle(.tint)
              .frame(width: 40, height: 40).background(ShaftTheme.surface, in: Circle())
              .accessibilityHidden(true)
          }
          .padding(16)
          .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 16))
          .contentShape(Rectangle()).accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("novels.resume")
      }
      BrowseLinks { shelfLink }
    }
  }

  private var shelfLink: some View {
    NavigationLink(value: NovelRoute.shelf) {
      BrowseRow(title: "本地书库", symbol: "books.vertical",
                detail: books.entries.isEmpty ? "导入 TXT，离线阅读" : "\(books.entries.count) 本")
    }
    .accessibilityIdentifier("novels.books")
  }

  private func restore(_ query: String) {
    searchPresented = false
    options = history.options(for: query, in: .novel, signedIn: session.user != nil)
    input = query
    submit(query)
  }

  private func submit(_ query: String) {
    switch PixivSearchInput(query) {
    case .empty: return
    case .id(let id), .work(.novel(let id)): directID = id
    case .invalidLink, .work: invalidLink = true
    case .query(let value):
      history.record(value, in: .novel, options: options)
      keyword = value
    }
  }

  private var selectedFeed: NovelFeed {
    switch section {
    case .recommended: .recommendations
    case .latest: .latest
    case .ranking: .ranking(ranking, date: rankingDate.map(rankingDay))
    }
  }
}

struct NovelFeedView<Header: View>: View {
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  let feed: NovelFeed
  let emptyMessage: String
  var contentRevision = 0
  let header: () -> Header

  init(feed: NovelFeed, emptyMessage: String, contentRevision: Int = 0,
       @ViewBuilder header: @escaping () -> Header = { EmptyView() }) {
    self.feed = feed
    self.emptyMessage = emptyMessage
    self.contentRevision = contentRevision
    self.header = header
  }


  private var ownBookmarks: Bool {
    if case .bookmarks(let owner, _, _) = feed { return session.user?.id == owner }
    return false
  }

  private var searchFilter: ContentFilter {
    var filter = preferences.filter
    if case .search(_, let options) = feed, let visibility = options.aiVisibility {
      filter.aiVisibility = visibility
    }
    return filter
  }

  var body: some View {
    let key = feed.snapshotKey(accountID: session.user?.id)
    let revision = session.revision
    let filter = searchFilter
    PagedFeedView(
      feed: feed, emptyMessage: emptyMessage,
      contentRevision: contentRevision &+ preferences.filterRevision,
      fallbackURL: feed.pixivWebURL,
      snapshot: key.map { key in
        {
          let cached: [Novel] = await session.snapshots.load(for: key)
          return cached.filter { filter.allows($0) }
        }
      },
      header: header,
      loadPage: { feed, cursor, access in
        let page = try await session.client.novels(feed, cursor: cursor, access: access)
        if cursor == nil, let key, session.revision == revision, !Task.isCancelled {
          await session.snapshots.save(page.items, for: key)
        }
        return page.filtering { filter.allows($0) }
      }
    ) { novels in
      NovelList(novels: novels, ownBookmarks: ownBookmarks)
    }
  }
}

struct NovelList: View {
  @Environment(\.openWorkInSplitPane) private var openWork
  let novels: [Novel]
  var ownBookmarks = false
  var managesReadLater = false
  @State private var batch: BatchWorkList?

  var body: some View {
    LazyVStack(spacing: 12) {
      ForEach(novels) { novel in
        Group {
          if let openWork {
            Button {
              openWork(.novel(novel))
            } label: {
              NovelCard(novel: novel)
            }
          } else {
            NavigationLink(value: NovelRoute.detail(novel)) { NovelCard(novel: novel) }
          }
        }
        .buttonStyle(.plain)
        .contextMenu {
          SaveNovelForLaterButton(novel: novel)
          Button {
            batch = BatchWorkList(novels: novels, startingAt: novel.id, ownBookmarks: ownBookmarks)
          } label: {
            Label("批量选择", systemImage: "checkmark.circle")
          }
        }
      }
    }
    .sheet(item: $batch) { list in
      NavigationStack { BatchWorkSelectionView(list: list, managesReadLater: managesReadLater) }
    }
  }
}

private struct SaveNovelForLaterButton: View {
  @Environment(LibraryStore.self) private var library
  let novel: Novel

  var body: some View {
    let saved = library.containsNovel(novel.id)
    Button {
      library.toggle(novel)
    } label: {
      Label(saved ? "移出稍后再看" : "稍后再看", systemImage: saved ? "clock.badge.checkmark" : "clock")
    }
    .accessibilityIdentifier("novel.later")
    .accessibilityValue(saved ? "已加入" : "未加入")
  }
}

private struct NovelCard: View {
  let novel: Novel

  var body: some View {
    HStack(alignment: .top, spacing: 14) {
      if let cover = novel.cover {
        PixivImage(url: cover, maxPixels: 360, label: novel.title, contentMode: .fill)
          .frame(width: 62, height: 84)
          .clipShape(RoundedRectangle(cornerRadius: 12))
          .accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 5) {
        Text(novel.title)
          .font(ShaftTheme.title(16, relativeTo: .headline))
          .lineLimit(3)
        if !novel.creator.isEmpty {
          Text(novel.creator)
            .font(.subheadline)
            .foregroundStyle(ShaftTheme.muted)
        }
        if let series = novel.series {
          Text(series.title)
            .font(.footnote)
            .foregroundStyle(ShaftTheme.muted)
            .lineLimit(2)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(14)
    .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 22))
    .contentShape(RoundedRectangle(cornerRadius: 22))
    .accessibilityElement(children: .combine)
  }
}

struct NovelDetailView: View {
  @Environment(SessionStore.self) private var session
  @Environment(NovelLibraryStore.self) private var library
  @Environment(HistoryStore.self) private var history
  let id: Int64
  let initial: Novel?
  @State private var fetched: Novel?
  @State private var error: String?
  @State private var actionError: String?
  @State private var retry = 0
  @State private var bookmark: Bool?
  @State private var updatingBookmark = false

  private struct LoadKey: Hashable {
    let session: UUID
    let retry: Int
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        if let novel = fetched ?? initial {
          header(novel)
          actions(novel)
          if !novel.caption.isEmpty {
            Text(novel.caption.plainPixivCaption)
              .textSelection(.enabled)
          }
          if !novel.tags.isEmpty {
            WorkTagsView(tags: novel.tags, translations: novel.tagTranslations, novel: true)
          }
          if let series = novel.series {
            NavigationLink(value: SeriesRoute(kind: .novel, series: series)) {
              Label(series.title, systemImage: "list.bullet")
                .frame(minHeight: 48)
            }
          }
          if session.user != nil {
            NavigationLink(value: CommentRoute(work: .novel(novel.id))) {
              Label("小说评论", systemImage: "bubble.left")
                .frame(minHeight: 48)
            }
          }
          Link(destination: novel.pixivURL) {
            Label("在 Pixiv 打开", systemImage: "arrow.up.right")
              .frame(minHeight: 48)
          }
        } else if error == nil {
          ProgressView("加载小说…")
            .frame(maxWidth: .infinity, minHeight: 240)
        }
        if let error {
          ShaftStatus(title: "小说详情加载失败", icon: "wifi.exclamationmark", message: error) {
            retry += 1
          }
          if fetched == nil, initial == nil, id > 0 {
            Link(destination: Novel.pixivURL(id: id)) {
              Label("在 Pixiv 网页中打开", systemImage: "arrow.up.right")
                .frame(minHeight: 44)
            }
          }
        }
      }
      .padding(20)
      .frame(maxWidth: 720, alignment: .leading)
      .frame(maxWidth: .infinity)
    }
    .background(ShaftTheme.background)
    .navigationTitle("小说详情")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if let novel = fetched ?? initial {
        ToolbarItem(placement: .topBarTrailing) {
          SaveNovelForLaterButton(novel: novel)
        }
      }
      ToolbarItem(placement: .topBarTrailing) {
        ShareLink(item: Novel.pixivURL(id: id)) {
          Label("分享小说", systemImage: "square.and.arrow.up")
        }
      }
      if let novel = fetched ?? initial {
        ToolbarItem(placement: .topBarTrailing) {
          WorkFilterMenu(work: .novel(novel.id), creator: novel.creatorID, tags: novel.tags)
        }
      }
    }
    .alert(
      "收藏失败",
      isPresented: Binding(
        get: { actionError != nil }, set: { if !$0 { actionError = nil } }
      )
    ) {
      Button("好", role: .cancel) { actionError = nil }
    } message: {
      Text(actionError ?? "")
    }
    .task(id: LoadKey(session: session.revision, retry: retry)) { await load() }
  }

  private func header(_ novel: Novel) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      if let cover = novel.cover {
        PixivImage(url: cover, maxPixels: 960, label: novel.title)
          .frame(height: 210)
          .clipShape(RoundedRectangle(cornerRadius: 22))
      }
      Text(novel.title)
        .font(ShaftTheme.title(26, relativeTo: .title))
        .accessibilityAddTraits(.isHeader)
      if !novel.creator.isEmpty {
        if let id = novel.creatorID, id > 0 {
          NavigationLink(value: ArtistRoute(id: id, name: novel.creator)) {
            Label(novel.creator, systemImage: "person.crop.circle")
              .frame(minHeight: 44)
          }
        } else {
          Text(novel.creator)
            .foregroundStyle(ShaftTheme.muted)
        }
      }
      if let count = novel.textLength, count > 0 {
        Text("\(count) 字符")
          .font(.footnote)
          .foregroundStyle(ShaftTheme.muted)
      }
    }
  }

  private func actions(_ novel: Novel) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      NavigationLink(value: NovelRoute.reader(novel)) {
        Label(
          library.readingState(for: NovelShelfEntry.key(pixivID: id)).position == nil
            ? "开始阅读" : "继续阅读", systemImage: "book")
      }
      .buttonStyle(ShaftPrimaryButton())
      if session.user != nil {
        let change = session.pendingChange(.novelBookmark, targetID: id)
        if let selected = change?.enabled ?? bookmark {
          Button {
            Task { await updateBookmark(!selected) }
          } label: {
            Label(
              selected ? "取消 Pixiv 收藏" : "收藏到 Pixiv",
              systemImage: selected ? "bookmark.fill" : "bookmark"
            )
            .frame(minHeight: 48)
          }
          .disabled(updatingBookmark)
        } else {
          Menu {
            Button("收藏到 Pixiv") { Task { await updateBookmark(true) } }
            Button("取消 Pixiv 收藏") { Task { await updateBookmark(false) } }
          } label: {
            Label("Pixiv 收藏", systemImage: "bookmark").frame(minHeight: 48)
          }
          .disabled(updatingBookmark)
        }
        if let change { ChangeIndicator(change: change) }
        BookmarkEditorButton(
          content: .novel, id: id, workTags: novel.tags, translations: novel.tagTranslations
        ) {
          bookmark = true
        }
      }
    }
  }

  private func load() async {
    let revision = session.revision
    fetched = nil
    bookmark = nil
    error = nil
    if let initial { await visit(initial) }
    do {
      let loaded = try await session.request { access in
        try await session.client.novel(id: id, access: access)
      }
      try Task.checkCancellation()
      guard session.revision == revision else { return }
      fetched = loaded
      bookmark = loaded.isBookmarked
      if initial == nil { await visit(loaded) }
    } catch {
      if !Task.isCancelled, session.revision == revision { self.error = error.localizedDescription }
    }
  }

  private func visit(_ novel: Novel) async {
    await history.visit(
      HistoryEntry(kind: .novel, targetID: novel.id, title: novel.title, thumbnail: novel.cover),
      accountID: session.user?.id)
  }

  private func updateBookmark(_ enabled: Bool) async {
    guard !updatingBookmark else { return }
    let revision = session.revision
    updatingBookmark = true
    defer { updatingBookmark = false }
    do {
      try await session.setNovelBookmark(enabled, novelID: id)
      if session.revision == revision { bookmark = enabled }
    } catch {
      if session.revision == revision { actionError = error.localizedDescription }
    }
  }
}

struct NovelMarkersView: View {
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  @State private var error: String?
  @State private var removing: Set<Int64> = []

  var body: some View {
    Group {
      if session.user != nil {
        PagedFeedView(
          feed: true, emptyMessage: "没有 Pixiv 小说书签。",
          contentRevision: session.novelMarkerRevision &+ preferences.filterRevision,
          loadPage: { _, cursor, access in
            let page = try await session.client.novelMarkers(cursor: cursor, access: access)
            return page.filtering { preferences.filter.allows($0.novel) }
          }
        ) { items in
          LazyVStack(spacing: 12) {
            ForEach(items) { item in
              VStack(alignment: .leading, spacing: 8) {
                NavigationLink(value: NovelRoute.marker(item.novel, page: item.page)) {
                  NovelCard(novel: item.novel)
                }
                .buttonStyle(.plain)
                HStack {
                  Text("第 \(item.page) 页").font(.footnote).foregroundStyle(.secondary)
                  Spacer()
                  Button("移除书签") { remove(item) }
                    .font(.footnote)
                    .disabled(removing.contains(item.id))
                }
              }
            }
          }
        }
      } else {
        ShaftStatus(title: "登录后查看 Pixiv 书签", icon: "bookmark")
          .frame(maxHeight: .infinity)
      }
    }
    .navigationTitle("Pixiv 小说书签")
    .alert(
      "书签操作失败",
      isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })
    ) {
      Button("好", role: .cancel) {}
    } message: {
      Text(error ?? "")
    }
  }

  private func remove(_ item: MarkedNovel) {
    guard removing.insert(item.id).inserted else { return }
    let scope = session.revision
    Task {
      defer { removing.remove(item.id) }
      do { try await session.setNovelMarker(page: nil, novelID: item.id) } catch {
        if session.revision == scope { self.error = error.localizedDescription }
      }
    }
  }
}

struct NovelShelfView: View {
  @Environment(NovelLibraryStore.self) private var library
  @State private var query = ""
  @State private var importing = false
  @State private var showImporter = false
  @State private var selectingDirectory = false
  @AppStorage("localNovelEncoding.v1") private var encoding = LocalNovelEncoding.automatic
  @State private var importSummary: String?
  @State private var deleting: NovelShelfEntry?
  @State private var error: String?

  private var matches: [NovelShelfEntry] {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !term.isEmpty else { return library.entries }
    return library.entries.filter {
      $0.title.localizedStandardContains(term) || $0.creator.localizedStandardContains(term)
    }
  }

  private var shelfList: some View {
    List {
      let entries = matches
      if let loadError = library.loadError {
        ShaftStatus(title: "无法打开书库", icon: "books.vertical", message: loadError) {
          library.reload()
        }
      } else if library.entries.isEmpty {
        VStack(spacing: 12) {
          Image(systemName: "books.vertical")
            .font(.system(size: 36))
            .foregroundStyle(.secondary)
            .accessibilityHidden(true)
          Text("书库为空").font(.headline)
          Text("导入 TXT，或在小说阅读器里将正文存入书库。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
          importMenu(emptyShelf: true)
            .buttonStyle(.borderedProminent)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.top, 4)
        }
        .frame(maxWidth: 340)
        .padding(.horizontal, 12)
        .padding(.vertical, 36)
        .frame(maxWidth: .infinity)
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
      } else if entries.isEmpty {
        ContentUnavailableView.search(text: query)
          .listRowBackground(Color.clear)
      }
      ForEach(entries) { entry in
        NavigationLink(value: NovelRoute.stored(entry)) {
          HStack(spacing: 12) {
            Image(systemName: entry.pixivID == nil ? "doc.text" : "book.closed")
              .font(.title3).foregroundStyle(.tint)
              .frame(width: 38, height: 46)
              .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 8))
              .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
              Text(entry.title).font(.headline)
              Text(entry.creator.isEmpty ? (entry.pixivID == nil ? "TXT" : "Pixiv") : entry.creator)
                .font(.subheadline)
                .foregroundStyle(ShaftTheme.muted)
            }
          }
          .padding(.vertical, 4)
        }
        .accessibilityIdentifier("shelf.\(entry.id)")
        .swipeActions {
          Button(role: .destructive) {
            deleting = entry
          } label: {
            Label("移除", systemImage: "trash")
          }
        }
      }
    }
    .scrollContentBackground(.hidden)
    .background(ShaftTheme.background)
    .navigationTitle("本地书库")
  }

  var body: some View {
    Group {
      if library.entries.isEmpty {
        shelfList
      } else {
        shelfList.searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic),
                             prompt: "搜索书名或作者")
      }
    }
    .toolbar {
      if !library.entries.isEmpty || library.loadError != nil {
        ToolbarItem(placement: .topBarTrailing) {
          importMenu(emptyShelf: false)
        }
      }
    }
    .fileImporter(
      isPresented: $showImporter,
      allowedContentTypes: selectingDirectory ? [.folder] : [.plainText],
      allowsMultipleSelection: !selectingDirectory
    ) { result in
      guard !importing else { return }
      Task { await importText(result) }
    }
    .alert(
      "导入结果",
      isPresented: Binding(
        get: { importSummary != nil }, set: { if !$0 { importSummary = nil } })
    ) {
      Button("好", role: .cancel) {}
    } message: {
      Text(importSummary ?? "")
    }
    .confirmationDialog(
      "从书库移除？",
      isPresented: Binding(
        get: { deleting != nil }, set: { if !$0 { deleting = nil } }
      ), titleVisibility: .visible, presenting: deleting
    ) { entry in
      Button("移除", role: .destructive) {
        do { try library.remove(entry) } catch { self.error = error.localizedDescription }
        deleting = nil
      }
    } message: { entry in
      Text(entry.title)
    }
    .alert(
      "书库操作失败",
      isPresented: Binding(
        get: { error != nil }, set: { if !$0 { error = nil } }
      )
    ) {
      Button("好", role: .cancel) { error = nil }
    } message: {
      Text(error ?? "")
    }
  }

  private func importMenu(emptyShelf: Bool) -> some View {
    Menu {
      Button("选择 TXT 文件", systemImage: "doc") { browseFiles(choosingDirectory: false) }
      Button("选择 TXT 文件夹", systemImage: "folder") { browseFiles(choosingDirectory: true) }
      Picker("文本编码", selection: $encoding) {
        ForEach(LocalNovelEncoding.allCases) { item in
          Text(item.rawValue).tag(item)
        }
      }
    } label: {
      if importing {
        ProgressView().accessibilityLabel("正在导入 TXT")
      } else if emptyShelf {
        Label {
          Text("导入 TXT")
        } icon: {
          Image(systemName: "square.and.arrow.down")
        }
        .labelStyle(.titleAndIcon)
      } else {
        Label("导入 TXT", systemImage: "plus")
      }
    }
    .disabled(importing)
    .accessibilityIdentifier("shelf.import")
  }

  private func browseFiles(choosingDirectory: Bool) {
    selectingDirectory = choosingDirectory
    showImporter = true
  }

  private func importText(_ result: Result<[URL], Error>) async {
    importing = true
    defer { importing = false }
    do {
      let selection = try result.get()
      guard !selection.isEmpty else { return }
      let imported = await library.importText(from: selection, encoding: encoding)
      let details = imported.failures.prefix(3).joined(separator: "\n")
      let summary =
        "导入 \(imported.imported) 本，跳过 \(imported.duplicates) 本重复书籍，\(imported.failures.count) 项失败。"
      importSummary = details.isEmpty ? summary : summary + "\n" + details
    } catch {
      self.error = error.localizedDescription
    }
  }
}
