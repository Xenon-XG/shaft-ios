import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

struct ArtworkDetailView: View {
  @Environment(SessionStore.self) private var session
  @Environment(LibraryStore.self) private var library
  @Environment(HistoryStore.self) private var history
  @Environment(DownloadStore.self) private var downloads
  @Environment(PlazaConnection.self) private var plaza
  @Environment(\.dynamicTypeSize) private var typeSize

  let id: Int64
  let initial: Artwork?
  @State private var artwork: Artwork?
  @State private var pages: [ArtworkPage] = []
  @State private var isBookmarked: Bool?
  @State private var isUpdatingBookmark = false
  @State private var error: String?
  @State private var bookmarkError: String?
  @State private var downloadError: String?
  @State private var addingDownload = false
  @State private var retry = 0
  @State private var openingPage: OpenPage?
  @State private var animationArtwork: Artwork?
  @State private var plazaShare: PlazaShare?
  @State private var previewPage = 0
  @State private var localPages = DownloadedPageFiles()

  private struct PlazaShare: Identifiable {
    let id = UUID()
    let artwork: Artwork
    let owner: Int64
    let scope: UUID
  }

  private struct OpenPage: Identifiable {
    let id: Int
    let title: String
    let pages: [ArtworkPage]
    let isManga: Bool
    let series: WorkSeries?
  }
  private struct LoadKey: Hashable {
    let artwork: Int64
    let session: UUID
    let retry: Int
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        if let item = displayedArtwork {
          gallery(item)
          header(item)
          actionBar(item)
          metadata(item)
        } else if error == nil {
          ProgressView("加载作品…")
            .frame(maxWidth: .infinity, minHeight: 300)
        }
        if error != nil, localPages.artworkID == id, !visiblePages.isEmpty {
          HStack {
            Label("正在显示已下载的作品", systemImage: "checkmark.circle")
              .font(.footnote).foregroundStyle(.secondary)
            Spacer()
            Button("刷新作品信息", systemImage: "arrow.clockwise") { retry += 1 }
              .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
          }
        } else if let error {
          ShaftStatus(
            title: "无法加载完整作品", icon: "wifi.exclamationmark",
            message: error
          ) { retry += 1 }
          if displayedArtwork == nil, id > 0,
            let website = URL(string: "https://www.pixiv.net/artworks/\(id)")
          {
            Link(destination: website) {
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
    .navigationTitle("作品")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if let item = displayedArtwork {
        ToolbarItem(placement: .topBarTrailing) {
          ShareLink(item: item.pixivURL) {
            Label("分享作品", systemImage: "square.and.arrow.up")
          }
          .accessibilityIdentifier("artwork.share")
        }
        ToolbarItem(placement: .topBarTrailing) {
          WorkFilterMenu(work: .illustration(item.id), creator: item.creatorID, tags: item.tags)
        }
      }
    }
    .sheet(item: $plazaShare) { share in
      PlazaComposerView(connection: plaza, owner: share.owner, scope: share.scope, replyTo: nil, artwork: share.artwork)
    }
    .fullScreenCover(item: $openingPage) { page in
      ArtworkViewer(
        artworkID: id, title: page.title, pages: page.pages, firstPage: page.id, isManga: page.isManga,
        series: page.series
      ) { workID, index in
        if workID == id, visiblePages.indices.contains(index) { previewPage = index }
      }
    }
    .fullScreenCover(item: $animationArtwork) { item in
      UgoiraPlayer(artwork: item)
    }
    .alert(
      "收藏失败",
      isPresented: Binding(
        get: { bookmarkError != nil },
        set: { if !$0 { bookmarkError = nil } }
      )
    ) {
      Button("好", role: .cancel) { bookmarkError = nil }
    } message: {
      Text(bookmarkError ?? "")
    }
    .alert(
      "无法加入下载队列",
      isPresented: Binding(
        get: { downloadError != nil }, set: { if !$0 { downloadError = nil } }
      )
    ) {
      Button("好", role: .cancel) { downloadError = nil }
    } message: {
      Text(downloadError ?? "")
    }
    .modifier(LoadDownloadedPages(artworkID: id, pages: $localPages))
    .onChange(of: id) { _, _ in previewPage = 0 }
    .task(id: LoadKey(artwork: id, session: session.revision, retry: retry)) { await load() }
  }

  private var displayedArtwork: Artwork? {
    artwork ?? initial ?? library.artworks.first { $0.id == id }
  }

  private var visiblePages: [ArtworkPage] {
    if !pages.isEmpty { return pages }
    guard let item = displayedArtwork else { return [] }
    guard let download = localPages.download, download.id == item.id else { return item.pages }
    return download.pages(supplementing: item.pages, expectedCount: item.pageCount)
  }

  private func header(_ item: Artwork) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      Text(item.title)
        .font(ShaftTheme.title(26, relativeTo: .title))
        .accessibilityAddTraits(.isHeader)
      if !item.creator.isEmpty {
        if let id = item.creatorID, id > 0 {
          NavigationLink(value: ArtistRoute(id: id, name: item.creator)) {
            Label(item.creator, systemImage: "person.crop.circle")
              .font(ShaftTheme.body(15, relativeTo: .subheadline))
              .frame(minHeight: 44)
          }
        } else {
          Text(item.creator)
            .font(ShaftTheme.body(15, relativeTo: .subheadline))
            .foregroundStyle(ShaftTheme.muted)
        }
      }
      if item.kind == .animation {
        Button {
          animationArtwork = item
        } label: {
          Label("播放动图", systemImage: "play")
        }
        .buttonStyle(ShaftPrimaryButton())
      }
      if item.kind == .manga, !visiblePages.isEmpty {
        let previous = library.readingPage(for: id).flatMap {
          visiblePages.indices.contains($0) ? $0 : nil
        }
        Button {
          openPage(previous ?? 0, for: item)
        } label: {
          Label(previous.map { "继续阅读 · 第 \($0 + 1) 页" } ?? "阅读漫画", systemImage: "book")
        }
        .buttonStyle(ShaftPrimaryButton())
      }
    }
  }

  private func actionBar(_ item: Artwork) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      let layout = typeSize.isAccessibilitySize
        ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
        : AnyLayout(HStackLayout(spacing: 4))
      layout { artworkActions(item) }
        .buttonStyle(.plain)
        .padding(4)
        .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 16))
      if session.user != nil, let change = session.pendingChange(.artworkBookmark, targetID: id) {
        ChangeIndicator(change: change)
      }
    }
  }

  @ViewBuilder
  private func artworkActions(_ item: Artwork) -> some View {
    let saved = library.contains(item.id)
    Button {
      library.toggle(item)
    } label: {
      actionLabel(saved ? "已加入稍后" : "稍后再看", symbol: saved ? "clock.badge.checkmark" : "clock")
    }
    .accessibilityLabel(saved ? "移出稍后再看" : "稍后再看")
    .accessibilityValue(saved ? "已加入" : "未加入")
    .accessibilityAddTraits(saved ? [.isSelected] : [])
    .accessibilityIdentifier("artwork.later")
    if session.user != nil {
      let change = session.pendingChange(.artworkBookmark, targetID: id)
      if let selected = change?.enabled ?? isBookmarked {
        Button {
          Task { await setBookmark(!selected) }
        } label: {
          actionLabel(selected ? "已收藏" : "收藏", symbol: selected ? "bookmark.fill" : "bookmark")
        }
        .disabled(isUpdatingBookmark)
        .accessibilityLabel(selected ? "取消 Pixiv 收藏" : "收藏到 Pixiv")
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .accessibilityIdentifier("artwork.bookmark")
      } else {
        Menu {
          Button("收藏到 Pixiv") { Task { await setBookmark(true) } }
          Button("取消 Pixiv 收藏") { Task { await setBookmark(false) } }
        } label: {
          actionLabel("收藏", symbol: "bookmark")
        }
        .disabled(isUpdatingBookmark)
        .accessibilityLabel("Pixiv 收藏")
        .accessibilityIdentifier("artwork.bookmark")
      }
    }
    if downloads.downloads.contains(where: { $0.id == item.id }) {
      NavigationLink { DownloadsView() } label: {
        actionLabel("查看下载", symbol: "tray.full")
      }
      .accessibilityIdentifier("artwork.download")
    } else if item.kind != .animation, !visiblePages.isEmpty {
      Button { Task { await addDownload(item) } } label: {
        actionLabel(addingDownload ? "正在加入" : "下载原图", symbol: "arrow.down.circle")
      }
      .disabled(addingDownload)
      .accessibilityLabel(addingDownload ? "正在加入下载队列" : "下载整部作品原图")
      .accessibilityIdentifier("artwork.download")
    }
  }

  private func actionLabel(_ title: String, symbol: String) -> some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 5))
    return layout {
      Image(systemName: symbol).font(.title3.weight(.medium)).foregroundStyle(.tint)
        .accessibilityHidden(true)
      Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
    }
    .padding(.horizontal, 10).padding(.vertical, 6)
    .frame(maxWidth: .infinity, minHeight: 48, alignment: typeSize.isAccessibilitySize ? .leading : .center)
    .contentShape(Rectangle())
  }

  @ViewBuilder
  private func gallery(_ item: Artwork) -> some View {
    let available = visiblePages
    if available.isEmpty {
      PixivImage(url: item.thumbnail, maxPixels: 880, label: item.title, showsRetry: true)
        .frame(height: 260)
        .clipShape(RoundedRectangle(cornerRadius: 22))
    } else {
      let index = min(previewPage, available.count - 1)
      let page = available[index]
      VStack(alignment: .leading, spacing: 8) {
        Button { openPage(index, for: item) } label: {
          Color.clear
            .aspectRatio(max(0.85, ratio(page, cover: index == 0 ? item : nil)), contentMode: .fit)
            .frame(maxHeight: 460)
            .frame(maxWidth: .infinity)
            .overlay {
              PixivImage(url: page.image, maxPixels: 1600, label: item.title,
                         localFile: localPages.file(for: item.id, at: index, original: page.original))
            }
            .clipShape(RoundedRectangle(cornerRadius: 18))
            .overlay(alignment: .bottomTrailing) {
              HStack(spacing: 6) {
                if available.count > 1 {
                  Text("\(index + 1) / \(available.count)").monospacedDigit()
                }
                Image(systemName: "arrow.up.left.and.arrow.down.right")
              }
              .font(.caption.weight(.semibold)).foregroundStyle(.white)
              .padding(.horizontal, 9).padding(.vertical, 7)
              .background(.black.opacity(0.72), in: Capsule()).padding(10)
              .accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开第 \(index + 1) 页大图")
        .accessibilityIdentifier("artwork.preview")
        if available.count > 1 {
          ScrollViewReader { proxy in
            ScrollView(.horizontal) {
              LazyHStack(spacing: 7) {
                ForEach(available.indices, id: \.self) { number in
                  Button { previewPage = number } label: {
                    PixivImage(url: available[number].image, maxPixels: 180,
                               label: "", contentMode: .fill, cacheThumbnail: true,
                               localFile: localPages.file(for: item.id, at: number, original: available[number].original))
                      .frame(width: 52, height: 52).clipShape(RoundedRectangle(cornerRadius: 9))
                      .overlay {
                        if number == index {
                          RoundedRectangle(cornerRadius: 9).strokeBorder(.white, lineWidth: 4)
                          RoundedRectangle(cornerRadius: 9).strokeBorder(.tint, lineWidth: 2)
                        }
                      }
                  }
                  .buttonStyle(.plain)
                  .accessibilityLabel("预览第 \(number + 1) 页")
                  .accessibilityAddTraits(number == index ? [.isSelected] : [])
                  .accessibilityIdentifier("artwork.thumbnail.\(number)")
                  .id(number)
                }
              }
            }
            .scrollIndicators(.hidden)
            .onChange(of: index) { _, newPage in proxy.scrollTo(newPage, anchor: .center) }
          }
        }
      }
    }
  }

  private func openPage(_ index: Int, for item: Artwork) {
    let pages = visiblePages
    guard pages.indices.contains(index) else { return }
    openingPage = OpenPage(
      id: index, title: item.title, pages: pages, isManga: item.kind == .manga, series: item.series)
  }

  private func metadata(_ item: Artwork) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      if let owner = session.user?.id, plaza.owner == owner, plaza.client != nil {
        Button("分享到广场", systemImage: "bubble.left.and.bubble.right") {
          plazaShare = PlazaShare(artwork: item, owner: owner, scope: plaza.revision)
        }
        .frame(minHeight: 44)
      }
      if let series = item.series {
        NavigationLink(value: SeriesRoute(kind: .manga, series: series, creatorID: item.creatorID))
        {
          Label(series.title, systemImage: "rectangle.stack")
            .frame(minHeight: 48)
        }
      }
      if session.user != nil {
        BookmarkEditorButton(
          content: .artwork, id: item.id, workTags: item.tags, translations: item.tagTranslations
        ) {
          isBookmarked = true
        }
        NavigationLink(value: CommentRoute(work: .illustration(item.id))) {
          Label("作品评论", systemImage: "bubble.left")
            .frame(minHeight: 48)
        }
        NavigationLink {
          ArtworkFeedView(feed: .related(item.id), emptyMessage: "暂时没有相关作品。")
            .navigationTitle("相关作品")
        } label: {
          Label("相关作品", systemImage: "square.grid.2x2")
            .frame(minHeight: 48)
        }
      }
      if !item.caption.isEmpty {
        Text(item.caption.plainPixivCaption)
          .textSelection(.enabled)
      }
      if !item.tags.isEmpty {
        WorkTagsView(tags: item.tags, translations: item.tagTranslations)
      }
      Link(destination: item.pixivURL) {
        Label("在 Pixiv 打开", systemImage: "arrow.up.right")
          .frame(minHeight: 48)
      }
    }
  }

  private func addDownload(_ item: Artwork) async {
    guard !addingDownload else { return }
    addingDownload = true
    defer { addingDownload = false }
    do {
      try await downloads.add(item, pages: visiblePages)
    } catch {
      downloadError = error.localizedDescription
    }
  }

  private func ratio(_ page: ArtworkPage, cover: Artwork?) -> CGFloat {
    guard let width = page.width ?? cover?.coverWidth, let height = page.height ?? cover?.coverHeight,
      width > 0, height > 0
    else { return 0.8 }
    return min(3, max(0.36, CGFloat(width) / CGFloat(height)))
  }

  private func load() async {
    let revision = session.revision
    error = nil
    artwork = nil
    pages = []
    isBookmarked = nil
    if let initial { await visit(initial) }
    do {
      let item: Artwork
      if session.user == nil, let initial, !initial.pages.isEmpty {
        item = initial
      } else {
        item = try await session.request { access in
          try await session.client.artwork(id: id, access: access)
        }
      }
      try Task.checkCancellation()
      guard session.revision == revision else { return }
      artwork = item
      if initial == nil { await visit(item) }
      if session.user != nil { isBookmarked = item.isBookmarked }
      let loadedPages = try await session.client.pages(for: item)
      try Task.checkCancellation()
      guard session.revision == revision else { return }
      pages = loadedPages
    } catch {
      if !Task.isCancelled, session.revision == revision { self.error = error.localizedDescription }
    }
  }

  private func visit(_ item: Artwork) async {
    await history.visit(
      HistoryEntry(
        kind: .artwork, targetID: item.id, title: item.title,
        thumbnail: item.thumbnail, artworkKind: item.kind), accountID: session.user?.id)
  }

  private func setBookmark(_ enabled: Bool) async {
    guard !isUpdatingBookmark else { return }
    let revision = session.revision
    isUpdatingBookmark = true
    defer { isUpdatingBookmark = false }
    do {
      try await session.setBookmark(enabled, artworkID: id)
      if session.revision == revision { isBookmarked = enabled }
    } catch {
      if session.revision == revision { bookmarkError = error.localizedDescription }
    }
  }
}

private struct DownloadedPageFiles {
  var download: ArtworkDownload?
  var files: [URL] = []
  var artworkID: Int64? { download?.id }

  func file(for id: Int64, at page: Int, original: URL?) -> URL? {
    guard let download, id == download.id, files.indices.contains(page) else { return nil }
    if let original, download.originals[page] != original { return nil }
    return files[page]
  }
}

private struct LoadDownloadedPages: ViewModifier {
  @Environment(DownloadStore.self) private var downloads
  let artworkID: Int64
  @Binding var pages: DownloadedPageFiles

  func body(content: Content) -> some View {
    let completed = downloads.downloads.first { $0.id == artworkID && $0.status == .complete }
    content.task(id: completed?.id) {
      guard let completed else { pages = DownloadedPageFiles(); return }
      let files = try? await downloads.files(for: completed.id)
      guard !Task.isCancelled else { return }
      if let files, files.count == completed.pageCount {
        pages = DownloadedPageFiles(download: completed, files: files)
      } else {
        pages = DownloadedPageFiles()
      }
    }
  }
}

private struct ArtworkViewer: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  @Environment(LibraryStore.self) private var library
  @Environment(HistoryStore.self) private var history
  @AppStorage("mangaReadingDirection") private var mangaDirection = ReadingDirection.rightToLeft
  @AppStorage("mangaNightMode.v1") private var mangaNightMode = false
  let isManga: Bool
  let series: WorkSeries?
  let onClose: (Int64, Int) -> Void
  @State private var artworkID: Int64
  @State private var artworkTitle: String
  @State private var pages: [ArtworkPage]
  @State private var selection: Int
  @State private var scrollPage: Int?
  @State private var download: Task<Void, Never>?
  @State private var export: OriginalExport?
  @State private var isExporting = false
  @State private var error: String?
  @State private var showingOriginals: Set<Int> = []
  @State private var tool: ImageTool?
  @State private var showingContents = false
  @State private var chapterTask: Task<Void, Never>?
  @State private var chapterError: String?
  @State private var localPages = DownloadedPageFiles()

  private enum ImageTool: Identifiable {
    case editor(URL, filename: String)
    case wallpaper(URL, page: Int)
    case reverseSearch(URL)
    case upscale(URL, filename: String)
    case translate(Int)

    var id: String {
      switch self {
      case .wallpaper(let url, let page): "wallpaper-\(page)-\(url.absoluteString)"
      case .editor(let url, _): "edit-\(url.absoluteString)"
      case .reverseSearch(let url): "search-\(url.absoluteString)"
      case .upscale(let url, _): "upscale-\(url.absoluteString)"
      case .translate(let index): "translate-\(index)"
      }
    }
  }

  init(artworkID: Int64, title: String, pages: [ArtworkPage], firstPage: Int, isManga: Bool,
       series: WorkSeries?, onClose: @escaping (Int64, Int) -> Void) {
    self.isManga = isManga
    self.series = series
    self.onClose = onClose
    _artworkID = State(initialValue: artworkID)
    _artworkTitle = State(initialValue: title)
    _pages = State(initialValue: pages)
    _selection = State(initialValue: firstPage)
    _scrollPage = State(initialValue: firstPage)
  }

  var body: some View {
    NavigationStack {
      reader
        .background(Color.black)
        .navigationTitle("\(selection + 1) / \(pages.count)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .topBarLeading) {
            Button("关闭", systemImage: "xmark") { dismiss() }
              .labelStyle(.iconOnly).accessibilityIdentifier("viewer.close")
          }
          if pages.count > 1 {
            ToolbarItem(placement: .principal) {
              Button { showingContents = true } label: {
                HStack(spacing: 5) {
                  Text("\(selection + 1) / \(pages.count)").monospacedDigit()
                  Image(systemName: "chevron.down").font(.caption.bold())
                }
                .frame(minWidth: 48, minHeight: 44)
              }
              .accessibilityLabel(isManga ? "页码与书签" : "跳转到页码")
              .accessibilityValue("第 \(selection + 1) 页，共 \(pages.count) 页")
              .accessibilityIdentifier("viewer.pages")
            }
          }
          if isManga {
            ToolbarItem(placement: .topBarTrailing) { mangaMenu }
          }
          if pages.indices.contains(selection) {
            ToolbarItemGroup(placement: .topBarTrailing) {
              if download != nil {
                ProgressView().accessibilityLabel("正在准备导出")
              } else {
                let page = pages[selection]
                Button(page.original == nil ? "导出当前图" : "导出原图", systemImage: "square.and.arrow.up") {
                  startExport(page.original ?? page.image, page: selection)
                }
                .labelStyle(.iconOnly).accessibilityIdentifier("viewer.export")
              }
              imageTools.disabled(download != nil)
            }
          }
        }
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(Color.black, for: .navigationBar)
    }
    .preferredColorScheme(.dark)
    .modifier(LoadDownloadedPages(artworkID: artworkID, pages: $localPages))
    .onAppear { rememberPage() }
    .onChange(of: selection) { _, _ in rememberPage() }
    .onChange(of: mangaDirection) { _, direction in
      if direction == .vertical { scrollPage = selection }
    }
    .sheet(isPresented: $showingContents) { pageDirectory }
    .sheet(item: $tool) { tool in
      switch tool {
      case .wallpaper(let url, let page): WallpaperView(artworkID: artworkID, pageIndex: page, url: url)
      case .editor(let url, let filename):
        ArtworkEditorView(url: url, filename: filename, localFile: localFile(at: selection))
      case .reverseSearch(let url): ReverseArtworkSearchView(url: url)
      case .upscale(let url, let filename): ArtworkUpscaleView(url: url, filename: filename)
      case .translate(let index):
        MangaTranslationView(artworkID: artworkID, pages: pages, firstPage: index)
      }
    }
    .fileExporter(
      isPresented: $isExporting, document: export?.document,
      contentType: export?.type ?? .data, defaultFilename: export?.filename
    ) { result in
      if case .failure(let failure) = result { error = failure.localizedDescription }
      export = nil
    }
    .alert(
      "导出失败",
      isPresented: Binding(
        get: { error != nil }, set: { if !$0 { error = nil } }
      )
    ) {
      Button("好", role: .cancel) { error = nil }
    } message: {
      Text(error ?? "")
    }
    .onDisappear {
      onClose(artworkID, selection)
      download?.cancel()
      chapterTask?.cancel()
    }
    .modifier(RecordReadingStatistics(point: readingPoint))
  }

  private var readingPoint: ReadingPoint? {
    guard isManga, tool == nil, !showingContents, !isExporting, chapterTask == nil else { return nil }
    return ReadingPoint(
      key: String(artworkID), kind: .manga, pixivID: artworkID, title: artworkTitle,
      position: selection, count: pages.count)
  }

  private var mangaMenu: some View {
    let marked = library.bookmarkedPages(for: artworkID).contains(selection)
    return Menu {
      Picker("阅读方向", selection: $mangaDirection) {
        ForEach(ReadingDirection.allCases) { direction in
          Text(direction.rawValue).tag(direction)
        }
      }
      Toggle("反色夜间模式", isOn: $mangaNightMode)
      Button {
        library.toggleBookmark(at: selection, for: artworkID)
      } label: {
        Label(marked ? "移除此页书签" : "添加本页书签", systemImage: marked ? "bookmark.slash" : "bookmark")
      }
      if pages.count == 1 {
        Button("页码与书签", systemImage: "list.bullet") { showingContents = true }
      }
    } label: {
      Label("漫画阅读选项", systemImage: "book")
    }
  }

  private var pageDirectory: some View {
    NavigationStack {
      List {
        if let series, session.user != nil {
          Section("漫画系列") {
            NavigationLink(series.title) { chapterDirectory(series) }
          }
        }
        let bookmarks = library.bookmarkedPages(for: artworkID).filter {
          pages.indices.contains($0)
        }
        if isManga && !bookmarks.isEmpty {
          Section("书签") {
            ForEach(bookmarks, id: \.self) { index in
              pageLink(index)
                .swipeActions {
                  Button("移除书签", role: .destructive) {
                    library.toggleBookmark(at: index, for: artworkID)
                  }
                }
            }
          }
        }
        Section("全部页码") {
          ForEach(pages.indices, id: \.self) { index in
            pageLink(index)
          }
        }
      }
      .navigationTitle(isManga ? "页码与书签" : "跳转到页码")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭", systemImage: "xmark") {
            chapterTask?.cancel()
            showingContents = false
          }
          .labelStyle(.iconOnly)
        }
      }
    }
  }

  private func chapterDirectory(_ series: WorkSeries) -> some View {
    VStack(spacing: 0) {
      if chapterTask != nil {
        ProgressView("加载章节…").padding(12)
      }
      if let chapterError {
        Text(chapterError).font(.footnote).foregroundStyle(.secondary).padding(8)
      }
      PagedFeedView(
        feed: series, emptyMessage: "系列暂时没有章节。",
        contentRevision: preferences.filterRevision,
        loadPage: { series, cursor, access in
          let result = try await session.client.mangaSeries(series, cursor: cursor, access: access)
          return result.episodes.filtering { preferences.filter.allows($0) }
        }
      ) { episodes in
        LazyVStack(spacing: 8) {
          ForEach(episodes) { chapter in
            Button {
              openChapter(chapter.id)
            } label: {
              HStack {
                Text(chapter.title)
                Spacer()
                if chapter.id == artworkID {
                  Image(systemName: "checkmark").accessibilityLabel("正在阅读")
                }
              }
              .frame(minHeight: 48)
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(chapterTask != nil)
          }
        }
      }
    }
    .navigationTitle(series.title)
    .navigationBarTitleDisplayMode(.inline)
    .onDisappear { chapterTask?.cancel() }
  }

  private func openChapter(_ id: Int64) {
    guard chapterTask == nil else { return }
    if id == artworkID {
      showingContents = false
      return
    }
    chapterError = nil
    let scope = session.revision
    chapterTask = Task {
      defer { chapterTask = nil }
      do {
        let chapter = try await session.request { access in
          try await session.client.artwork(id: id, access: access)
        }
        let nextPages = try await session.client.pages(for: chapter)
        try Task.checkCancellation()
        guard session.revision == scope else { return }
        guard !nextPages.isEmpty else { throw PixivError.missingPages }
        let previous = library.readingPage(for: chapter.id) ?? 0
        let index = nextPages.indices.contains(previous) ? previous : 0
        artworkID = chapter.id
        artworkTitle = chapter.title
        pages = nextPages
        selection = index
        scrollPage = index
        showingOriginals = []
        library.saveReadingPage(index, for: chapter.id)
        showingContents = false
        await history.visit(
          HistoryEntry(
            kind: .artwork, targetID: chapter.id, title: chapter.title,
            thumbnail: chapter.thumbnail, artworkKind: .manga
          ), accountID: session.user?.id)
      } catch {
        if !Task.isCancelled { chapterError = error.localizedDescription }
      }
    }
  }

  private func pageLink(_ index: Int) -> some View {
    Button {
      selection = index
      if mangaDirection == .vertical { scrollPage = index }
      showingContents = false
    } label: {
      HStack {
        Text("第 \(index + 1) 页")
        Spacer()
        if selection == index {
          Image(systemName: "checkmark").accessibilityLabel("正在阅读")
        }
      }
      .frame(minHeight: 44)
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(selection == index ? [.isSelected] : [])
    .accessibilityIdentifier("viewer.page.\(index)")
  }

  @ViewBuilder
  private func readableImage(_ page: ArtworkPage, at index: Int, zoom: Bool) -> some View {
    let image = PixivImage(
      url: displayURL(page, at: index), maxPixels: zoom ? 3_200 : 2_000,
      label: "第 \(index + 1) 页", showsRetry: true, allowsZoom: zoom,
      localFile: localFile(at: index))
    if isManga && mangaNightMode { image.colorInvert() } else { image }
  }

  private var imageTools: some View {
    let index = selection
    let page = pages[index]
    return Menu {
      if page.original != nil, localFile(at: index) == nil {
        Button(showingOriginals.contains(index) ? "显示预览图" : "显示原图", systemImage: "photo") {
          if !showingOriginals.insert(index).inserted { showingOriginals.remove(index) }
        }
      }
      Button("制作壁纸", systemImage: "iphone") { tool = .wallpaper(page.original ?? page.image, page: index) }
      Button("滤镜与抠图", systemImage: "camera.filters") {
        tool = .editor(page.original ?? page.image, filename: "pixiv-\(artworkID)-p\(index + 1)")
      }
      Button("AI 超分辨率", systemImage: "arrow.up.left.and.arrow.down.right") {
        tool = .upscale(page.original ?? page.image, filename: "pixiv-\(artworkID)-p\(index + 1)")
      }
      Divider()
      Button("以图搜图", systemImage: "magnifyingglass") {
        tool = .reverseSearch(page.image)
      }
      if isManga {
        Button("漫画翻译", systemImage: "character.book.closed") { tool = .translate(index) }
      }
    } label: {
      Label("图片工具", systemImage: "slider.horizontal.3").labelStyle(.iconOnly)
    }
    .accessibilityIdentifier("viewer.tools")
  }

  private func displayURL(_ page: ArtworkPage, at index: Int) -> URL {
    if showingOriginals.contains(index), let original = page.original { return original }
    return page.image
  }

  private func localFile(at index: Int) -> URL? {
    guard pages.indices.contains(index) else { return nil }
    return localPages.file(for: artworkID, at: index, original: pages[index].original)
  }

  @ViewBuilder
  private var reader: some View {
    if isManga && mangaDirection == .vertical {
      ScrollView {
        LazyVStack(spacing: 4) {
          ForEach(Array(pages.enumerated()), id: \.offset) { index, page in
            Color.clear
              .aspectRatio(verticalRatio(page), contentMode: .fit)
              .overlay {
                readableImage(page, at: index, zoom: false)
              }
              .clipped()
              .id(index)
          }
        }
        .scrollTargetLayout()
        .frame(maxWidth: 900)
        .frame(maxWidth: .infinity)
      }
      .scrollPosition(id: $scrollPage, anchor: .top)
      .onChange(of: scrollPage) { _, value in
        if let value, pages.indices.contains(value) { selection = value }
      }
    } else {
      TabView(selection: $selection) {
        ForEach(Array(pages.enumerated()), id: \.offset) { index, page in
          readableImage(page, at: index, zoom: true).tag(index)
        }
      }
      .tabViewStyle(.page(indexDisplayMode: .never))
      .environment(
        \.layoutDirection, isManga && mangaDirection == .rightToLeft ? .rightToLeft : .leftToRight)
    }
  }

  private func verticalRatio(_ page: ArtworkPage) -> CGFloat {
    guard let width = page.width, let height = page.height, width > 0, height > 0
    else { return 0.72 }
    return max(0.1, CGFloat(width) / CGFloat(height))
  }

  private func rememberPage() {
    if isManga { library.saveReadingPage(selection, for: artworkID) }
  }

  private enum ReadingDirection: String, CaseIterable, Identifiable {
    case leftToRight = "从左到右"
    case rightToLeft = "从右到左"
    case vertical = "竖向滚动"
    var id: Self { self }
  }

  private func startExport(_ original: URL, page: Int) {
    guard download == nil else { return }
    let sourceArtwork = artworkID
    let local = localFile(at: page)
    download = Task {
      defer { download = nil }
      do {
        let data: Data
        let fileURL: URL
        if let local, let saved = await Task.detached(priority: .userInitiated, operation: {
          try? Data(contentsOf: local, options: .mappedIfSafe)
        }).value {
          data = saved
          fileURL = local
        } else {
          data = try await session.client.image(at: original, route: preferences.imageRoute)
          fileURL = original
        }
        try Task.checkCancellation()
        export = OriginalExport(
          document: BinaryExportFile(data: data),
          type: UTType(filenameExtension: fileURL.pathExtension) ?? .data,
          filename: "pixiv-\(sourceArtwork)-p\(page + 1)")
        isExporting = true
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }

  private struct OriginalExport {
    let document: BinaryExportFile
    let type: UTType
    let filename: String
  }
}

struct BinaryExportFile: FileDocument {
  static let readableContentTypes: [UTType] = [.data]
  let data: Data

  init(data: Data) { self.data = data }

  init(configuration: ReadConfiguration) throws {
    guard let data = configuration.file.regularFileContents else {
      throw CocoaError(.fileReadCorruptFile)
    }
    self.data = data
  }

  func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
    FileWrapper(regularFileWithContents: data)
  }
}
