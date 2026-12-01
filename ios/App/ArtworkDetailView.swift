import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

struct ArtworkDetailView: View {
  @Environment(SessionStore.self) private var session
  @Environment(LibraryStore.self) private var library
  @Environment(HistoryStore.self) private var history
  @Environment(DownloadStore.self) private var downloads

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

  private struct OpenPage: Identifiable {
    let id: Int
    let pages: [ArtworkPage]
    let isManga: Bool
  }
  private struct LoadKey: Hashable {
    let session: UUID
    let retry: Int
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 22) {
        if let item = artwork ?? initial {
          header(item)
          gallery(item)
          metadata(item)
        } else if error == nil {
          ProgressView("加载作品…")
            .frame(maxWidth: .infinity, minHeight: 300)
        }
        if let error {
          ShaftStatus(
            title: "无法加载完整作品", icon: "wifi.exclamationmark",
            message: error
          ) { retry += 1 }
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
      if let item = artwork ?? initial {
        ToolbarItem(placement: .topBarTrailing) {
          ShareLink(item: item.pixivURL) {
            Label("分享作品", systemImage: "square.and.arrow.up")
          }
        }
        ToolbarItem(placement: .topBarTrailing) {
          WorkFilterMenu(work: .illustration(item.id), creator: item.creatorID, tags: item.tags)
        }
      }
    }
    .fullScreenCover(item: $openingPage) { page in
      ArtworkViewer(artworkID: id, pages: page.pages, firstPage: page.id, isManga: page.isManga)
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
    .task(id: LoadKey(session: session.revision, retry: retry)) { await load() }
  }

  private var visiblePages: [ArtworkPage] {
    pages.isEmpty ? ((artwork ?? initial)?.pages ?? []) : pages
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
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) { artworkActions(item) }
        VStack(alignment: .leading, spacing: 0) { artworkActions(item) }
      }
    }
  }

  @ViewBuilder
  private func artworkActions(_ item: Artwork) -> some View {
    let saved = library.contains(item.id)
    Button {
      library.toggle(item)
    } label: {
      Label(
        saved ? "移出稍后再看" : "稍后再看",
        systemImage: saved ? "clock.badge.checkmark" : "clock"
      )
      .frame(minHeight: 48)
    }
    if session.user != nil {
      let change = session.pendingChange(.artworkBookmark, targetID: id)
      if let selected = change?.enabled ?? isBookmarked {
        Button {
          Task { await setBookmark(!selected) }
        } label: {
          Label(
            selected ? "取消 Pixiv 收藏" : "收藏到 Pixiv",
            systemImage: selected ? "bookmark.fill" : "bookmark"
          )
          .frame(minHeight: 48)
        }
        .disabled(isUpdatingBookmark)
      } else {
        Menu {
          Button("收藏到 Pixiv") { Task { await setBookmark(true) } }
          Button("取消 Pixiv 收藏") { Task { await setBookmark(false) } }
        } label: {
          Label("Pixiv 收藏", systemImage: "bookmark").frame(minHeight: 48)
        }
        .disabled(isUpdatingBookmark)
      }
      if let change { ChangeIndicator(change: change) }
    }
  }

  @ViewBuilder
  private func gallery(_ item: Artwork) -> some View {
    if visiblePages.isEmpty {
      PixivImage(url: item.thumbnail, maxPixels: 880, label: item.title, showsRetry: true)
        .frame(height: 260)
        .clipShape(RoundedRectangle(cornerRadius: 22))
    }
    LazyVStack(spacing: 12) {
      ForEach(Array(visiblePages.enumerated()), id: \.offset) { index, page in
        Button {
          openPage(index, for: item)
        } label: {
          Color.clear
            .aspectRatio(ratio(page), contentMode: .fit)
            .overlay {
              PixivImage(
                url: page.image, maxPixels: 1800,
                label: "第 \(index + 1) 页")
            }
            .clipShape(RoundedRectangle(cornerRadius: 22))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("打开第 \(index + 1) 页大图")
      }
    }
  }

  private func openPage(_ index: Int, for item: Artwork) {
    let pages = visiblePages
    guard pages.indices.contains(index) else { return }
    openingPage = OpenPage(id: index, pages: pages, isManga: item.kind == .manga)
  }

  private func metadata(_ item: Artwork) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      if downloads.downloads.contains(where: { $0.id == item.id }) {
        NavigationLink {
          DownloadsView()
        } label: {
          Label("查看下载", systemImage: "arrow.down.circle")
            .frame(minHeight: 48)
        }
      } else if item.kind != .animation, !visiblePages.isEmpty {
        Button {
          Task { await addDownload(item) }
        } label: {
          Label("下载整部作品原图", systemImage: "arrow.down.circle")
            .frame(minHeight: 48)
        }
        .disabled(addingDownload)
      }
      if let series = item.series {
        NavigationLink(value: SeriesRoute(kind: .manga, series: series, creatorID: item.creatorID))
        {
          Label(series.title, systemImage: "rectangle.stack")
            .frame(minHeight: 48)
        }
      }
      if session.user != nil {
        BookmarkEditorButton(content: .artwork, id: item.id, workTags: item.tags) {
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
        Text(item.tags.map { "#\($0)" }.joined(separator: "  "))
          .font(.subheadline)
          .foregroundStyle(ShaftTheme.muted)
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

  private func ratio(_ page: ArtworkPage) -> CGFloat {
    guard let width = page.width, let height = page.height, width > 0, height > 0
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
      HistoryEntry(kind: .artwork, targetID: item.id, title: item.title, thumbnail: item.thumbnail))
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

private struct ArtworkViewer: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  @Environment(LibraryStore.self) private var library
  @AppStorage("mangaReadingDirection") private var mangaDirection = ReadingDirection.rightToLeft
  let artworkID: Int64
  let pages: [ArtworkPage]
  let isManga: Bool
  @State private var selection: Int
  @State private var scrollPage: Int?
  @State private var download: Task<Void, Never>?
  @State private var export: OriginalExport?
  @State private var isExporting = false
  @State private var error: String?
  @State private var showingOriginals: Set<Int> = []
  @State private var tool: ImageTool?

  private enum ImageTool: Identifiable {
    case editor(URL, filename: String)
    case reverseSearch(URL)
    case upscale(URL, filename: String)
    case translate(Int)

    var id: String {
      switch self {
      case .editor(let url, _): "edit-\(url.absoluteString)"
      case .reverseSearch(let url): "search-\(url.absoluteString)"
      case .upscale(let url, _): "upscale-\(url.absoluteString)"
      case .translate(let index): "translate-\(index)"
      }
    }
  }

  init(artworkID: Int64, pages: [ArtworkPage], firstPage: Int, isManga: Bool) {
    self.artworkID = artworkID
    self.pages = pages
    self.isManga = isManga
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
            Button("关闭") { dismiss() }
          }
          if isManga {
            ToolbarItem(placement: .topBarTrailing) {
              Menu {
                Picker("阅读方向", selection: $mangaDirection) {
                  ForEach(ReadingDirection.allCases) { direction in
                    Text(direction.rawValue).tag(direction)
                  }
                }
              } label: {
                Label("阅读方向", systemImage: "book")
              }
            }
          }
          ToolbarItem(placement: .topBarTrailing) {
            if download != nil {
              ProgressView().accessibilityLabel("正在下载原图")
            } else {
              imageTools
            }
          }
        }
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarBackground(Color.black, for: .navigationBar)
    }
    .preferredColorScheme(.dark)
    .onAppear { rememberPage() }
    .onChange(of: selection) { _, _ in rememberPage() }
    .onChange(of: mangaDirection) { _, direction in
      if direction == .vertical { scrollPage = selection }
    }
    .sheet(item: $tool) { tool in
      switch tool {
      case .editor(let url, let filename): ArtworkEditorView(url: url, filename: filename)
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
    .onDisappear { download?.cancel() }
  }

  private var imageTools: some View {
    let index = selection
    let page = pages[index]
    return Menu {
      if let original = page.original {
        Button(showingOriginals.contains(index) ? "显示预览图" : "显示原图") {
          if !showingOriginals.insert(index).inserted { showingOriginals.remove(index) }
        }
        Button("导出原图") { startExport(original, page: index) }
      } else {
        Button("导出当前图") { startExport(page.image, page: index) }
      }
      Button("滤镜与抠图") {
        tool = .editor(page.original ?? page.image, filename: "pixiv-\(artworkID)-p\(index + 1)")
      }
      Button("AI 超分辨率") {
        tool = .upscale(page.original ?? page.image, filename: "pixiv-\(artworkID)-p\(index + 1)")
      }
      Button("以图搜图") {
        tool = .reverseSearch(page.image)
      }
      if isManga {
        Button("漫画翻译") { tool = .translate(index) }
      }
    } label: {
      Label("图片工具", systemImage: "ellipsis.circle")
    }
  }

  private func displayURL(_ page: ArtworkPage, at index: Int) -> URL {
    if showingOriginals.contains(index), let original = page.original { return original }
    return page.image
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
                PixivImage(
                  url: displayURL(page, at: index), maxPixels: 2000, label: "第 \(index + 1) 页",
                  showsRetry: true)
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
          PixivImage(
            url: displayURL(page, at: index), maxPixels: 3200,
            label: "第 \(index + 1) 页", showsRetry: true, allowsZoom: true
          )
          .tag(index)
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
    download = Task {
      defer { download = nil }
      do {
        let data = try await session.client.image(at: original, route: preferences.imageRoute)
        try Task.checkCancellation()
        export = OriginalExport(
          document: BinaryExportFile(data: data),
          type: UTType(filenameExtension: original.pathExtension) ?? .data,
          filename: "pixiv-\(artworkID)-p\(page + 1)")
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
