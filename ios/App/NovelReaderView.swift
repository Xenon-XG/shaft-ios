import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

struct NovelReaderView: View {
  enum Source {
    case online(Novel)
    case stored(NovelShelfEntry)

    var title: String {
      switch self {
      case .online(let novel): novel.title
      case .stored(let book): book.title
      }
    }

    var creator: String {
      switch self {
      case .online(let novel): novel.creator
      case .stored(let book): book.creator
      }
    }

    var key: String {
      switch self {
      case .online(let novel): NovelShelfEntry.key(pixivID: novel.id)
      case .stored(let book): book.id
      }
    }

    var pixivID: Int64? {
      switch self {
      case .online(let novel): novel.id
      case .stored(let book): book.pixivID
      }
    }

    var usesPixivMarkup: Bool {
      switch self {
      case .online: true
      case .stored(let book): book.usesPixivMarkup
      }
    }
  }

  @Environment(SessionStore.self) private var session
  @Environment(NovelLibraryStore.self) private var library
  @Environment(DownloadStore.self) private var downloads
  @Environment(AppPreferences.self) private var preferences
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @ScaledMetric(relativeTo: .body) private var baseFontSize = 19.0
  @AppStorage("novelReaderTheme") private var theme = ReaderTheme.system
  @AppStorage("novelReaderFontStep") private var fontStep = 0
  @AppStorage("novelReaderLineSpacing") private var lineSpacing = 7.0

  let source: Source
  var startingServerPage: Int? = nil

  @State private var serverPage: Int?
  @State private var updatingMarker = false
  @State private var document: NovelDocument?
  @State private var blocks: [NovelBlock] = []
  @State private var position: Int?
  @State private var error: String?
  @State private var actionError: String?
  @State private var retry = 0
  @State private var panel: Panel?
  @State private var isExporting = false
  @State private var fileExport: NovelFileExport?
  @State private var exportTask: Task<Void, Never>?
  @State private var exportNotice: String?

  private struct NovelFileExport {
    let file: BinaryExportFile
    let type: UTType
    var missingImages = 0
  }

  private struct LoadKey: Hashable {
    let session: UUID
    let retry: Int
  }

  private enum Panel: String, Identifiable {
    case contents, settings
    var id: Self { self }
  }

  var body: some View {
    Group {
      if !blocks.isEmpty {
        readingContent
      } else if let error {
        ShaftStatus(title: "无法打开正文", icon: "book.closed", message: error) {
          retry += 1
        }
      } else {
        ProgressView("加载正文…")
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.background.ignoresSafeArea())
    .navigationTitle(source.title)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      if let document, !blocks.isEmpty {
        ToolbarItemGroup(placement: .topBarTrailing) {
          Button {
            panel = .contents
          } label: {
            Label("目录和书签", systemImage: "list.bullet")
          }
          if exportTask != nil {
            Button("取消 EPUB 导出") { exportTask?.cancel() }
          } else {
            readerMenu(document)
          }
        }
      }
    }
    .sheet(item: $panel) { panel in
      switch panel {
      case .contents:
        contentsPanel
      case .settings:
        settingsPanel
      }
    }
    .fileExporter(
      isPresented: $isExporting,
      document: fileExport?.file,
      contentType: fileExport?.type ?? .data, defaultFilename: exportName
    ) { result in
      switch result {
      case .success:
        if let count = fileExport?.missingImages, count > 0 {
          exportNotice = "EPUB 已导出，\(count) 张暂不可用的插图使用了占位文字或作品链接。"
        }
      case .failure(let error): actionError = error.localizedDescription
      }
      fileExport = nil
    }
    .alert(
      "操作失败",
      isPresented: Binding(
        get: { actionError != nil }, set: { if !$0 { actionError = nil } }
      )
    ) {
      Button("好", role: .cancel) { actionError = nil }
    } message: {
      Text(actionError ?? "")
    }
    .alert("EPUB 导出", isPresented: Binding(
      get: { exportNotice != nil }, set: { if !$0 { exportNotice = nil } })
    ) {
      Button("好", role: .cancel) { exportNotice = nil }
    } message: { Text(exportNotice ?? "") }
    .onDisappear { exportTask?.cancel() }
    .onChange(of: session.revision) { _, _ in exportTask?.cancel() }
    .task(id: LoadKey(session: session.revision, retry: retry)) { await load() }
  }

  private var readingContent: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 12) {
        ForEach(blocks) { block in
          blockView(block)
            .frame(maxWidth: .infinity, alignment: .leading)
            .id(block.id)
        }
      }
      .scrollTargetLayout()
      .padding(.horizontal, 24)
      .padding(.vertical, 22)
      .frame(maxWidth: 720)
      .frame(maxWidth: .infinity)
    }
    .scrollPosition(id: $position, anchor: .top)
    .safeAreaInset(edge: .bottom, spacing: 0) { readingFooter }
    .onChange(of: position) { _, value in
      if let value { library.savePosition(value, for: source.key) }
    }
  }

  @ViewBuilder
  private func blockView(_ block: NovelBlock) -> some View {
    switch block.content {
    case .paragraph(let parts):
      Text(attributed(parts))
        .font(.system(size: max(14, baseFontSize + Double(fontStep) * 2)))
        .foregroundStyle(theme.foreground)
        .lineSpacing(lineSpacing)
        .textSelection(.enabled)
    case .chapter(let title):
      Text(title)
        .font(ShaftTheme.title(24, relativeTo: .title2))
        .foregroundStyle(theme.foreground)
        .padding(.vertical, 10)
        .accessibilityAddTraits(.isHeader)
    case .pageBreak(let number):
      HStack(spacing: 12) {
        Rectangle().fill(theme.foreground.opacity(0.24)).frame(height: 1)
        Text("第 \(number) 页").font(.footnote).foregroundStyle(theme.foreground)
        Rectangle().fill(theme.foreground.opacity(0.24)).frame(height: 1)
      }
      .padding(.vertical, 8)
    case .jump(let page):
      if let target = pagePosition(page) {
        Button {
          jump(to: target)
        } label: {
          Label("跳到第 \(page) 页", systemImage: "arrow.turn.down.right")
            .foregroundStyle(theme.foreground)
            .frame(minHeight: 48)
        }
      }
    case .uploadedImage(let id):
      if let url = document?.imageURLs[id] {
        PixivImage(url: url, maxPixels: 1280, label: "小说插图", showsRetry: true)
          .frame(height: 300)
          .clipShape(RoundedRectangle(cornerRadius: 17))
      } else {
        Label("该插图暂不可用", systemImage: "photo")
          .font(.footnote)
          .foregroundStyle(theme.foreground)
      }
    case .artwork(let id, let page):
      NovelEmbeddedArtwork(id: id, page: page, textColor: theme.foreground)
    }
  }

  private var readingFooter: some View {
    HStack(spacing: 12) {
      if let prior = document?.previousID {
        NavigationLink(value: NovelRoute.id(prior)) {
          Label("上一篇", systemImage: "chevron.backward")
            .labelStyle(.iconOnly)
            .frame(minWidth: 48, minHeight: 48)
        }
      }
      Spacer()
      Text(progress.formatted(.percent.precision(.fractionLength(0))))
        .font(ShaftTheme.body(13, relativeTo: .footnote))
        .monospacedDigit()
        .accessibilityLabel("阅读进度 \(progress.formatted(.percent))")
      Spacer()
      if let next = document?.nextID {
        NavigationLink(value: NovelRoute.id(next)) {
          Label("下一篇", systemImage: "chevron.forward")
            .labelStyle(.iconOnly)
            .frame(minWidth: 48, minHeight: 48)
        }
      }
    }
    .foregroundStyle(theme.foreground)
    .tint(theme.foreground)
    .frame(maxWidth: 720, minHeight: 40)
    .padding(.horizontal, 20)
    .frame(maxWidth: .infinity)
    .background(theme.background)
    .overlay(alignment: .top) { Divider() }
  }

  private func readerMenu(_ document: NovelDocument) -> some View {
    let current = position ?? blocks.first?.id ?? 0
    let marked = library.readingState(for: source.key).bookmarks.contains(current)
    return Menu {
      Button {
        library.toggleBookmark(at: current, for: source.key)
      } label: {
        Label(marked ? "移除当前位置书签" : "添加书签", systemImage: marked ? "bookmark.slash" : "bookmark")
      }
      if session.user != nil, let id = source.pixivID {
        let page = pixivPage(at: current)
        Button {
          Task { await updateMarker(page, novelID: id) }
        } label: {
          Label("将第 \(page) 页设为 Pixiv 书签", systemImage: "bookmark.circle")
        }
        .disabled(updatingMarker)
        if let serverPage {
          if let destination = pagePosition(serverPage) {
            Button("跳到 Pixiv 书签 · 第 \(serverPage) 页") { jump(to: destination) }
          }
          Button("移除 Pixiv 书签") {
            Task { await updateMarker(nil, novelID: id) }
          }
          .disabled(updatingMarker)
        }
      }
      Button {
        panel = .settings
      } label: {
        Label("阅读设置", systemImage: "textformat.size")
      }
      if case .online(let novel) = source, library.entry(forPixivID: novel.id) == nil {
        Button {
          do { try library.save(document, for: novel) } catch {
            actionError = error.localizedDescription
          }
        } label: {
          Label("保存到本地书库", systemImage: "arrow.down.to.line")
        }
      }
      Button {
        fileExport = NovelFileExport(file: BinaryExportFile(data: Data(document.text.utf8)), type: .plainText)
        isExporting = true
      } label: {
        Label("导出 TXT", systemImage: "square.and.arrow.up")
      }
      Button {
        prepareEPUB(document)
      } label: {
        Label("导出 EPUB", systemImage: "books.vertical")
      }
    } label: {
      Label("阅读选项", systemImage: "ellipsis.circle")
    }
  }

  private func prepareEPUB(_ document: NovelDocument) {
    guard exportTask == nil else { return }
    let currentBlocks = blocks
    let title = source.title
    let creator = source.creator
    let url = source.pixivID.map(Novel.pixivURL(id:))
    let route = preferences.imageRoute
    let revision = session.revision
    exportTask = Task {
      defer { exportTask = nil }
      do {
        let references = NovelEPUB.illustrations(in: currentBlocks)
        var images: [NovelEPUB.Illustration: Data] = [:]
        var artworkPages: [Int64: [URL]] = [:]
        for reference in references {
          try Task.checkCancellation()
          let url: URL?
          switch reference {
          case .uploaded(let id):
            url = document.imageURLs[id]
          case .artwork(let id, let page):
            if artworkPages[id] == nil {
              artworkPages[id] = await embeddedArtworkPages(id)
            }
            let pages = artworkPages[id] ?? []
            url = page > 0 && pages.indices.contains(page - 1) ? pages[page - 1] : nil
          }
          if let url, let image = await exportJPEG(from: url, route: route) {
            images[reference] = image
          }
        }
        try Task.checkCancellation()
        let encoder = Task.detached(priority: .utility) { [images] in
          try NovelEPUB.encode(
            title: title, creator: creator, sourceURL: url, blocks: currentBlocks, images: images)
        }
        let data = try await withTaskCancellationHandler {
          try await encoder.value
        } onCancel: { encoder.cancel() }
        try Task.checkCancellation()
        guard session.revision == revision else { return }
        fileExport = NovelFileExport(
          file: BinaryExportFile(data: data), type: .epub, missingImages: references.count - images.count)
        isExporting = true
      } catch {
        if !Task.isCancelled { actionError = error.localizedDescription }
      }
    }
  }

  private func embeddedArtworkPages(_ id: Int64) async -> [URL] {
    if let files = try? await downloads.files(for: id) { return files }
    let artwork = try? await session.request { try await session.client.artwork(id: id, access: $0) }
    guard let artwork, !Task.isCancelled else { return [] }
    let pages = (try? await session.client.pages(for: artwork)) ?? artwork.pages
    return pages.map(\.image)
  }

  private func exportJPEG(from url: URL, route: PixivImageRoute) async -> Data? {
    if url.isFileURL {
      return try? await ArtworkImageCache.shared.localImage(at: url, size: 1536).jpegData(compressionQuality: 0.85)
    }
    return try? await ArtworkImageCache.shared.image(
      at: url, size: 1536, client: session.client, route: route).jpegData(compressionQuality: 0.85)
  }

  private var contentsPanel: some View {
    NavigationStack {
      List {
        Section("目录") {
          Button("开篇") { select(blocks.first?.id) }
          ForEach(blocks.filter { isHeading($0.content) }) { block in
            Button(heading(block.content)) { select(block.id) }
          }
        }
        if let serverPage, let marker = pagePosition(serverPage) {
          Section("Pixiv 书签") {
            Button("第 \(serverPage) 页") { select(marker) }
          }
        }
        Section("本地书签") {
          let bookmarks = library.readingState(for: source.key).bookmarks
            .filter { blocks.indices.contains($0) }
          if bookmarks.isEmpty {
            Text("暂无书签").foregroundStyle(ShaftTheme.muted)
          }
          ForEach(bookmarks, id: \.self) { id in
            Button(bookmarkTitle(id)) { select(id) }
              .swipeActions {
                Button("移除", role: .destructive) {
                  library.toggleBookmark(at: id, for: source.key)
                }
              }
          }
        }
      }
      .navigationTitle("目录和书签")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("完成") { panel = nil } }
    }
  }

  private var settingsPanel: some View {
    NavigationStack {
      Form {
        Picker("背景", selection: $theme) {
          ForEach(ReaderTheme.allCases) { theme in Text(theme.rawValue).tag(theme) }
        }
        Stepper("字号 \(19 + fontStep * 2)", value: $fontStep, in: -2...6)
        Stepper("行距 \(Int(lineSpacing))", value: $lineSpacing, in: 3...16)
      }
      .navigationTitle("阅读设置")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("完成") { panel = nil } }
    }
  }

  private var progress: Double {
    fraction(at: position ?? 0)
  }

  private func fraction(at id: Int) -> Double {
    guard blocks.count > 1 else { return blocks.isEmpty ? 0 : 1 }
    return Double(min(max(id, 0), blocks.count - 1)) / Double(blocks.count - 1)
  }

  private func bookmarkTitle(_ id: Int) -> String {
    let progress = fraction(at: id).formatted(.percent.precision(.fractionLength(0)))
    if case .paragraph(let parts) = blocks[id].content {
      let text = String(attributed(parts).characters).trimmingCharacters(in: .whitespaces)
      if !text.isEmpty { return "\(progress) · \(String(text.prefix(48)))" }
    }
    return "阅读进度 \(progress)"
  }

  private func pagePosition(_ page: Int) -> Int? {
    if page == 1 { return blocks.first?.id }
    return blocks.first { $0.content == .pageBreak(page) }?.id
  }

  private func pixivPage(at id: Int) -> Int {
    guard !blocks.isEmpty else { return 1 }
    for block in blocks.prefix(through: min(max(0, id), blocks.count - 1)).reversed() {
      if case .pageBreak(let page) = block.content { return page }
    }
    return 1
  }

  private func updateMarker(_ page: Int?, novelID: Int64) async {
    guard !updatingMarker else { return }
    updatingMarker = true
    let scope = session.revision
    defer { updatingMarker = false }
    do {
      try await session.setNovelMarker(page: page, novelID: novelID)
      if session.revision == scope { serverPage = page }
    } catch {
      if session.revision == scope { actionError = error.localizedDescription }
    }
  }

  private func isHeading(_ content: NovelBlock.Content) -> Bool {
    switch content {
    case .chapter, .pageBreak: true
    default: false
    }
  }

  private func heading(_ content: NovelBlock.Content) -> String {
    switch content {
    case .chapter(let title): title
    case .pageBreak(let number): "第 \(number) 页"
    default: ""
    }
  }

  private func select(_ id: Int?) {
    panel = nil
    if let id { jump(to: id) }
  }

  private func jump(to id: Int) {
    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) { position = id }
  }

  private func attributed(_ parts: [NovelText]) -> AttributedString {
    var result = AttributedString()
    for part in parts {
      switch part {
      case .text(let text):
        result += AttributedString(text)
      case .ruby(let text, let reading):
        result += AttributedString("\(text)（\(reading)）")
      case .link(let label, let url):
        var link = AttributedString(label)
        link.link = url
        result += link
      }
    }
    return result
  }

  private var exportName: String {
    let name = source.title.replacingOccurrences(of: "/", with: "／")
    return name.isEmpty ? "novel" : String(name.prefix(120))
  }

  private func load() async {
    error = nil
    blocks = []
    document = nil
    serverPage = nil
    let revision = session.revision
    do {
      let loaded: NovelDocument
      switch source {
      case .stored(let book):
        loaded = try await library.document(for: book)
      case .online(let novel):
        if let book = library.entry(forPixivID: novel.id) {
          loaded = try await library.document(for: book)
        } else {
          loaded = try await session.request { access in
            try await session.client.novelDocument(for: novel, access: access)
          }
        }
      }
      let usesPixivMarkup = source.usesPixivMarkup
      let parsed = await Task.detached(priority: .userInitiated) {
        loaded.blocks(pixivMarkup: usesPixivMarkup)
      }.value
      try Task.checkCancellation()
      guard session.revision == revision else { return }
      guard !parsed.isEmpty else { throw PixivError.unexpectedResponse }
      document = loaded
      blocks = parsed
      if session.user != nil { serverPage = loaded.markerPage ?? startingServerPage }
      if let requested = startingServerPage, let jump = pagePosition(requested) {
        position = jump
      } else if let previous = library.readingState(for: source.key).position,
        parsed.indices.contains(previous)
      {
        position = previous
      } else {
        position = serverPage.flatMap(pagePosition) ?? parsed.first?.id
      }
    } catch {
      if !Task.isCancelled, session.revision == revision { self.error = error.localizedDescription }
    }
  }
}

private struct NovelEmbeddedArtwork: View {
  @Environment(SessionStore.self) private var session
  let id: Int64
  let page: Int
  let textColor: Color
  @State private var image: URL?

  var body: some View {
    NavigationLink(value: ArtworkRoute.id(id)) {
      if let image {
        PixivImage(url: image, maxPixels: 1280, label: "Pixiv 插图，第 \(page) 张")
          .frame(height: 300)
          .clipShape(RoundedRectangle(cornerRadius: 17))
      } else {
        Label("打开 Pixiv 插图", systemImage: "photo")
          .foregroundStyle(textColor)
          .frame(minHeight: 48)
      }
    }
    .buttonStyle(.plain)
    .task(id: session.revision) {
      image = nil
      let artwork = try? await session.request { access in
        try await session.client.artwork(id: id, access: access)
      }
      guard let artwork, !Task.isCancelled else { return }
      let pages = (try? await session.client.pages(for: artwork)) ?? artwork.pages
      guard page > 0, pages.indices.contains(page - 1), !Task.isCancelled else { return }
      image = pages[page - 1].image
    }
  }
}

private enum ReaderTheme: String, CaseIterable, Identifiable {
  case system = "跟随系统"
  case light = "浅色"
  case sepia = "纸色"
  case dark = "深色"

  var id: Self { self }

  var background: Color {
    switch self {
    case .system: ShaftTheme.background
    case .light: .white
    case .sepia: Color(red: 0.97, green: 0.92, blue: 0.83)
    case .dark: Color(red: 0.07, green: 0.07, blue: 0.09)
    }
  }

  var foreground: Color {
    switch self {
    case .system: .primary
    case .light: Color(red: 0.14, green: 0.13, blue: 0.17)
    case .sepia: Color(red: 0.24, green: 0.17, blue: 0.11)
    case .dark: Color(red: 0.91, green: 0.88, blue: 0.95)
    }
  }
}
