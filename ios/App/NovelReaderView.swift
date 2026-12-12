import AVFoundation
import Combine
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
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.scenePhase) private var scenePhase
  @ScaledMetric(relativeTo: .body) private var baseFontSize = 19.0
  @AppStorage("novelReaderTheme") private var theme = ReaderTheme.system
  @AppStorage("novelReaderFontStep") private var fontStep = 0
  @AppStorage("novelReaderLineSpacing") private var lineSpacing = 7.0
  @AppStorage("novelReaderTypeface") private var typeface = ReaderTypeface.system
  @AppStorage("novelReaderFontWeight") private var fontWeight = ReaderFontWeight.regular
  @AppStorage("novelReaderLetterSpacing") private var letterSpacing = 0.0
  @AppStorage("novelReaderParagraphSpacing") private var paragraphSpacing = 12.0
  @AppStorage("novelReaderHorizontalMargin") private var horizontalMargin = 24.0
  @AppStorage("novelReaderVerticalMargin") private var verticalMargin = 22.0
  @AppStorage("novelReaderIndent") private var paragraphIndent = 0
  @AppStorage("novelSpeechLanguage") private var speechLanguage = NovelSpeechLanguage.automatic
  @AppStorage("novelSpeechSpeed") private var speechSpeed = 1.0
  @AppStorage("novelSpeechPitch") private var speechPitch = 1.0
  @AppStorage("novelSpeechFollow") private var speechFollow = true
  @AppStorage("novelReaderBreakMinutes") private var breakMinutes = 0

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
  @State private var seekPosition = 0.0
  @State private var isExporting = false
  @State private var fileExport: NovelFileExport?
  @State private var exportTask: Task<Void, Never>?
  @State private var exportNotice: String?
  @State private var speech = NovelSpeechPlayer()
  @State private var speechPreparation: Task<Void, Never>?
  @State private var finding = false
  @State private var searchOrigin = 0
  @State private var search = NovelTextSearch()
  @State private var results: NovelTextSearch.Results?
  @State private var hitIndex = 0
  @State private var searchFailure: String?
  @State private var breakDue = false
  @FocusState private var searchFocused: Bool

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
    case contents, settings, results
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
    .toolbar(.hidden, for: .tabBar)
    .toolbar {
      if let document, !blocks.isEmpty {
        ToolbarItemGroup(placement: .topBarTrailing) {
          if !finding {
            Button {
              searchOrigin = currentBlock
              finding = true
            } label: {
              Label("书内查找", systemImage: "magnifyingglass")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .accessibilityLabel("书内查找")
            .accessibilityIdentifier("reader.search")
          }
          bookmarkButton
          if exportTask != nil {
            Button("取消导出", systemImage: "stop.circle") { exportTask?.cancel() }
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
        settingsPanel.presentationDetents([.medium, .large])
      case .results:
        resultsPanel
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
    .onDisappear { cancelReaderActions() }
    .onChange(of: session.revision) { _, _ in cancelReaderActions() }
    .onChange(of: speech.blockID) { _, value in
      if speechFollow, !finding, let value { jump(to: value) }
    }
    .onChange(of: speech.failure) { _, value in
      if let value { actionError = value }
    }
    .onChange(of: speechLanguage) { _, _ in updateSpeechSettings() }
    .onChange(of: speechSpeed) { _, _ in updateSpeechSettings() }
    .onChange(of: speechPitch) { _, _ in updateSpeechSettings() }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification).receive(on: RunLoop.main)) { notice in
      if notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt == AVAudioSession.InterruptionType.began.rawValue {
        speech.interrupt()
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification).receive(on: RunLoop.main)) { notice in
      if notice.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
        speech.interrupt()
      }
    }
    .task(id: LoadKey(session: session.revision, retry: retry)) { await load() }
    .modifier(RecordReadingStatistics(point: readingPoint))
  }

  private var readingPoint: ReadingPoint? {
    guard panel == nil, !isExporting, !finding, document != nil,
      let index = position ?? blocks.first?.id else { return nil }
    return ReadingPoint(
      key: source.key, kind: .novel, pixivID: source.pixivID, title: source.title,
      position: index, count: blocks.count)
  }

  private var readingContent: some View {
    ScrollViewReader { proxy in
      readingScroll
        .onChange(of: panel == .results ? nil : currentHit) { _, hit in
          guard let hit else { return }
          reveal(hit, with: proxy)
        }
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      if finding {
        searchField
      } else if breakDue {
        breakBanner
      }
    }
    .task(id: reminderInterval) {
      let minutes = reminderInterval
      guard minutes > 0 else { return }
      do {
        try await Task.sleep(for: .seconds(minutes * 60))
        try Task.checkCancellation()
        breakDue = true
      } catch {}
    }
    .onChange(of: breakMinutes) { _, _ in breakDue = false }
  }

  private var readingScroll: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: paragraphSpacing) {
        ForEach(blocks) { block in
          blockView(block)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
              if speech.blockID == block.id {
                ShaftTheme.accent.opacity(0.15).clipShape(RoundedRectangle(cornerRadius: 6))
              }
            }
            .id(block.id)
        }
      }
      .scrollTargetLayout()
      .padding(.horizontal, horizontalMargin)
      .padding(.vertical, verticalMargin)
      .frame(maxWidth: 720)
      .frame(maxWidth: .infinity)
    }
    .scrollPosition(id: $position, anchor: .top)
    .scrollDismissesKeyboard(.interactively)
    .safeAreaInset(edge: .bottom, spacing: 0) {
      VStack(spacing: 0) {
        if speech.state != .idle || speechPreparation != nil { speechControls }
        if finding { searchNavigation } else { readingFooter }
      }
    }
    .onChange(of: position) { _, value in
      if let value { library.savePosition(value, for: source.key) }
    }
  }

  @ViewBuilder
  private func blockView(_ block: NovelBlock) -> some View {
    switch block.content {
    case .paragraph(let parts):
      Text(attributed(parts, indent: paragraphIndent, blockID: block.id))
        .tracking(letterSpacing)
        .font(.system(
          size: max(14, baseFontSize + Double(fontStep) * 2), weight: fontWeight.weight,
          design: typeface.design))
        .foregroundStyle(theme.foreground)
        .lineSpacing(lineSpacing)
        .textSelection(.enabled)
    case .chapter(let title):
      Text(highlighted(AttributedString(title), blockID: block.id))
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

  private var currentBlock: Int {
    let index = position ?? library.readingState(for: source.key).position ?? 0
    return blocks.indices.contains(index) ? index : 0
  }

  private var bookmarkButton: some View {
    let marked = library.readingState(for: source.key).bookmarks.contains(currentBlock)
    return Button {
      library.toggleBookmark(at: currentBlock, for: source.key)
    } label: {
      Label(marked ? "移除当前位置书签" : "添加当前位置书签", systemImage: marked ? "bookmark.fill" : "bookmark")
        .labelStyle(.iconOnly)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }
    .accessibilityAddTraits(marked ? .isSelected : [])
    .accessibilityIdentifier("reader.bookmark")
  }

  private var readingFooter: some View {
    ViewThatFits(in: .horizontal) {
      readingBar.labelStyle(.titleAndIcon)
      readingBar.labelStyle(.iconOnly)
    }
    .buttonStyle(.plain)
    .foregroundStyle(theme.foreground)
    .tint(theme.foreground)
    .frame(maxWidth: 720, minHeight: 48)
    .padding(.horizontal, 12)
    .frame(maxWidth: .infinity)
    .background(theme.background)
    .overlay(alignment: .top) {
      ProgressView(value: progress)
        .progressViewStyle(.linear)
        .tint(theme == .system ? ShaftTheme.accent : theme.foreground)
        .accessibilityHidden(true)
        .allowsHitTesting(false)
    }
  }

  private var readingBar: some View {
    HStack(spacing: 4) {
      if let prior = document?.previousID {
        NavigationLink(value: NovelRoute.id(prior)) {
          Label("上一篇", systemImage: "chevron.backward")
            .labelStyle(.iconOnly)
            .frame(minWidth: 48, minHeight: 48)
            .contentShape(Rectangle())
        }
      }
      Button {
        seekPosition = Double(currentBlock)
        panel = .contents
      } label: {
        Label("目录", systemImage: "list.bullet")
          .fixedSize().frame(minWidth: 44, minHeight: 44)
          .contentShape(Rectangle())
      }
      .accessibilityLabel("目录和书签").accessibilityIdentifier("reader.contents")
      Spacer(minLength: 0)
      Text(progress.formatted(.percent.precision(.fractionLength(0))))
        .font(ShaftTheme.body(13, relativeTo: .footnote))
        .monospacedDigit()
        .foregroundStyle(theme == .system ? ShaftTheme.accent : theme.foreground)
        .accessibilityLabel("阅读进度 \(progress.formatted(.percent))")
        .accessibilityIdentifier("reader.progress")
      Spacer(minLength: 0)
      Button {
        panel = .settings
      } label: {
        Label("排版", systemImage: "textformat.size")
          .fixedSize().frame(minWidth: 44, minHeight: 44)
          .contentShape(Rectangle())
      }
      .accessibilityLabel("阅读设置").accessibilityIdentifier("reader.settings")
      if let next = document?.nextID {
        NavigationLink(value: NovelRoute.id(next)) {
          Label("下一篇", systemImage: "chevron.forward")
            .labelStyle(.iconOnly)
            .frame(minWidth: 48, minHeight: 48)
            .contentShape(Rectangle())
        }
      }
    }
    .font(.subheadline.weight(.medium))
  }

  private func readerMenu(_ document: NovelDocument) -> some View {
    let current = currentBlock
    return Menu {
      if speech.state == .idle, speechPreparation == nil {
        Button("从当前位置朗读", systemImage: "speaker.wave.2") { startSpeech(at: current) }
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
            Button("跳到 Pixiv 书签 · 第 \(serverPage) 页", systemImage: "arrow.turn.down.right") { jump(to: destination) }
          }
          Button("移除 Pixiv 书签", systemImage: "bookmark.slash") {
            Task { await updateMarker(nil, novelID: id) }
          }
          .disabled(updatingMarker)
        }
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
      Button("导出 Markdown", systemImage: "doc.text") { prepareMarkdown(document) }
      Button {
        prepareEPUB(document)
      } label: {
        Label("导出 EPUB", systemImage: "books.vertical")
      }
    } label: {
      Label("阅读选项", systemImage: "ellipsis.circle")
    }
    .accessibilityIdentifier("reader.more")
  }

  private var speechControls: some View {
    HStack(spacing: 8) {
      if speechPreparation != nil {
        ProgressView("准备朗读…")
      } else {
        Label(speech.state == .paused ? "朗读已暂停" : "正在朗读", systemImage: "speaker.wave.2")
          .font(.subheadline)
        Spacer()
        Button(speech.state == .paused ? "继续朗读" : "暂停朗读",
               systemImage: speech.state == .paused ? "play.fill" : "pause.fill") {
          speech.togglePause()
        }
        .labelStyle(.iconOnly)
        .frame(minWidth: 44, minHeight: 44)
      }
      Button("停止朗读", systemImage: "stop.fill") {
        speechPreparation?.cancel()
        speech.stop()
      }
      .labelStyle(.iconOnly)
      .frame(minWidth: 44, minHeight: 44)
    }
    .foregroundStyle(theme.foreground)
    .tint(theme.foreground)
    .padding(.horizontal, 20)
    .frame(maxWidth: 720, minHeight: 48)
    .frame(maxWidth: .infinity)
    .background(theme.background)
    .overlay(alignment: .top) { Divider() }
  }

  private func startSpeech(at blockID: Int) {
    guard speechPreparation == nil, speech.state == .idle else { return }
    let blocks = self.blocks
    speechPreparation = Task {
      defer { speechPreparation = nil }
      let preparation = Task.detached(priority: .userInitiated) {
        NovelSpeechText.segments(from: blocks, startingAt: blockID)
      }
      let segments = await withTaskCancellationHandler {
        await preparation.value
      } onCancel: { preparation.cancel() }
      guard !Task.isCancelled else { return }
      do {
        try speech.start(segments, title: source.title, language: speechLanguage, speed: speechSpeed, pitch: speechPitch)
      } catch {
        actionError = error.localizedDescription
      }
    }
  }

  private func updateSpeechSettings() {
    if speech.state != .idle {
      speech.configure(language: speechLanguage, speed: speechSpeed, pitch: speechPitch)
    }
  }

  private func cancelReaderActions() {
    exportTask?.cancel()
    speechPreparation?.cancel()
    speech.stop()
  }

  private func prepareMarkdown(_ document: NovelDocument) {
    guard exportTask == nil else { return }
    let currentBlocks = blocks
    let title = source.title
    let creator = source.creator
    let pixivID = source.pixivID
    exportTask = Task {
      defer { exportTask = nil }
      let encoder = Task.detached(priority: .utility) {
        try NovelMarkdown.encode(
          title: title, creator: creator, pixivID: pixivID,
          blocks: currentBlocks, imageURLs: document.imageURLs)
      }
      do {
        let data = try await withTaskCancellationHandler {
          try await encoder.value
        } onCancel: { encoder.cancel() }
        try Task.checkCancellation()
        fileExport = NovelFileExport(
          file: BinaryExportFile(data: data), type: UTType(filenameExtension: "md") ?? .plainText)
        isExporting = true
      } catch {
        if !Task.isCancelled { actionError = error.localizedDescription }
      }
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
    let headings = blocks.filter { isHeading($0.content) }
    let currentHeading = headings.last { $0.id <= currentBlock }?.id
    return NavigationStack {
      List {
        if blocks.count > 1 {
          Section("阅读位置") {
            let layout = typeSize.isAccessibilitySize
              ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2)) : AnyLayout(HStackLayout(spacing: 12))
            layout {
              let destination = min(max(0, Int(seekPosition)), blocks.count - 1)
              let percentage = fraction(at: destination).formatted(.percent.precision(.fractionLength(0)))
              Slider(value: $seekPosition, in: 0...Double(blocks.count - 1), step: 1)
                .accessibilityLabel("阅读进度").accessibilityValue(percentage)
                .accessibilityIdentifier("reader.seek")
              Button {
                select(destination)
              } label: {
                Label("跳转 \(percentage)", systemImage: "arrow.forward.to.line")
                  .monospacedDigit().fixedSize()
                  .frame(minHeight: 44)
                  .contentShape(Rectangle())
              }
              .buttonStyle(.borderless)
              .accessibilityLabel("跳到 \(percentage)").accessibilityIdentifier("reader.seek.apply")
            }
          }
        }
        Section("目录") {
          contentsRow("开篇", current: currentHeading == nil) { select(blocks.first?.id) }
          ForEach(headings) { block in
            contentsRow(heading(block.content), current: currentHeading == block.id) { select(block.id) }
          }
        }
        if let serverPage, let marker = pagePosition(serverPage) {
          Section("Pixiv 书签") {
            Button("第 \(serverPage) 页", systemImage: "bookmark.circle") { select(marker) }
          }
        }
        Section("本地书签") {
          let bookmarks = library.readingState(for: source.key).bookmarks
            .filter { blocks.indices.contains($0) }
          if bookmarks.isEmpty {
            Text("暂无书签").foregroundStyle(ShaftTheme.muted)
          }
          ForEach(bookmarks, id: \.self) { id in
            Button(bookmarkTitle(id), systemImage: "bookmark.fill") { select(id) }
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

  private func contentsRow(_ title: String, current: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      HStack {
        Text(title).foregroundStyle(.primary)
        Spacer()
        if current {
          Image(systemName: "checkmark").foregroundStyle(.tint).accessibilityHidden(true)
        }
      }
      .contentShape(Rectangle())
    }
    .accessibilityAddTraits(current ? .isSelected : [])
  }

  private var settingsPanel: some View {
    NavigationStack {
      Form {
        Section("背景") {
          Picker("配色", selection: $theme) {
            ForEach(ReaderTheme.allCases) { theme in Text(theme.rawValue).tag(theme) }
          }
        }
        Section("排版") {
          Picker("字体", selection: $typeface) {
            ForEach(ReaderTypeface.allCases) { font in Text(font.rawValue).tag(font) }
          }
          Picker("字重", selection: $fontWeight) {
            ForEach(ReaderFontWeight.allCases) { weight in Text(weight.rawValue).tag(weight) }
          }
          Stepper("字号 \(19 + fontStep * 2)", value: $fontStep, in: -2...6)
          Stepper("行距 \(Int(lineSpacing))", value: $lineSpacing, in: 0...24)
          Stepper("段距 \(Int(paragraphSpacing))", value: $paragraphSpacing, in: 0...36, step: 2)
          Stepper("字距 \(letterSpacing.formatted(.number.precision(.fractionLength(1))))",
                  value: $letterSpacing, in: -0.5...3, step: 0.5)
          Stepper("首行缩进 \(paragraphIndent) 字", value: $paragraphIndent, in: 0...4)
          Stepper("左右边距 \(Int(horizontalMargin))", value: $horizontalMargin, in: 0...56, step: 4)
          Stepper("上下边距 \(Int(verticalMargin))", value: $verticalMargin, in: 0...64, step: 2)
          Button("恢复默认排版") { resetTypography() }
        }
        Section("阅读提醒") {
          Picker("连续阅读后提醒休息", selection: $breakMinutes) {
            Text("关闭").tag(0)
            ForEach([15, 20, 30, 45, 60], id: \.self) { minutes in
              Text("\(minutes) 分钟").tag(minutes)
            }
          }
        }
        Section("朗读") {
          Picker("语言", selection: $speechLanguage) {
            ForEach(NovelSpeechLanguage.allCases, id: \.self) { language in
              Text(language.rawValue).tag(language)
            }
          }
          Stepper("速度 \(speechSpeed.formatted(.number.precision(.fractionLength(2))))×",
                  value: $speechSpeed, in: 0.5...2, step: 0.25)
          Stepper("音高 \(speechPitch.formatted(.number.precision(.fractionLength(1))))×",
                  value: $speechPitch, in: 0.7...1.3, step: 0.1)
          Toggle("跟随朗读位置", isOn: $speechFollow)
        }
      }
      .navigationTitle("阅读设置")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("完成") { panel = nil } }
    }
  }

  private func resetTypography() {
    fontStep = 0
    lineSpacing = 7
    typeface = .system
    fontWeight = .regular
    letterSpacing = 0
    paragraphSpacing = 12
    horizontalMargin = 24
    verticalMargin = 22
    paragraphIndent = 0
  }

  private var progress: Double {
    fraction(at: currentBlock)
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

  private func attributed(_ parts: [NovelText], indent: Int = 0, blockID: Int? = nil) -> AttributedString {
    var result = AttributedString()
    for part in parts {
      var span = AttributedString(part.readerText)
      if case .link(_, let url) = part { span.link = url }
      result += span
    }
    if let blockID { result = highlighted(result, blockID: blockID) }
    if indent > 0, result.characters.first?.isWhitespace == false {
      result = AttributedString(String(repeating: "\u{3000}", count: indent)) + result
    }
    return result
  }

  private var exportName: String {
    let name = source.title.replacingOccurrences(of: "/", with: "／")
    return name.isEmpty ? "novel" : String(name.prefix(120))
  }

  private func load() async {
    closeSearch()
    breakDue = false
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
      if UserDefaults.standard.object(forKey: "recordBrowsingHistory.v1") as? Bool ?? true {
        library.recordOpening(source.key)
      }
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

private extension NovelReaderView {
  var reminderInterval: Int {
    guard scenePhase == .active, !breakDue else { return 0 }
    return min(max(breakMinutes, 0), 60)
  }

  var breakBanner: some View {
    HStack(spacing: 12) {
      Image(systemName: "eye").foregroundStyle(.tint).accessibilityHidden(true)
      Text("已连续阅读 \(breakMinutes) 分钟，休息一下眼睛吧。")
        .font(.subheadline)
      Spacer(minLength: 0)
      Button { breakDue = false } label: {
        Label("关闭休息提醒", systemImage: "xmark.circle.fill")
          .labelStyle(.iconOnly).frame(width: 44, height: 44)
      }
    }
    .padding(.horizontal, 16)
    .background(.regularMaterial)
  }

  var currentHit: NovelTextSearch.Hit? {
    guard let results, results.hits.indices.contains(hitIndex) else { return nil }
    return results.hits[hitIndex]
  }

  var searchField: some View {
    HStack(spacing: 8) {
      HStack(spacing: 0) {
        Menu {
          Toggle("区分大小写", isOn: $search.caseSensitive)
          Toggle("正则表达式", isOn: $search.regularExpression)
        } label: {
          Label("查找选项", systemImage: search.regularExpression || search.caseSensitive
            ? "line.3.horizontal.decrease.circle.fill" : "line.3.horizontal.decrease.circle")
            .labelStyle(.iconOnly)
            .frame(width: 44, height: 44)
        }
        .accessibilityIdentifier("reader.search.options")
        TextField(search.regularExpression ? "输入正则表达式" : "在书中查找", text: $search.query)
          .frame(minHeight: 44)
          .autocorrectionDisabled()
          .textInputAutocapitalization(.never)
          .focused($searchFocused)
          .submitLabel(.search)
          .onSubmit { searchFocused = false }
          .accessibilityIdentifier("reader.search.query")
        if !search.query.isEmpty {
          Button {
            search.query = ""
            searchFocused = true
          } label: {
            Label("清空查找内容", systemImage: "xmark.circle.fill")
              .labelStyle(.iconOnly).foregroundStyle(.secondary).frame(width: 44, height: 44)
          }
        }
      }
      .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 12))
      Button { closeSearch() } label: {
        Label("结束查找", systemImage: "xmark").labelStyle(.iconOnly)
          .frame(width: 44, height: 44).contentShape(Rectangle())
      }
      .accessibilityIdentifier("reader.search.close")
    }
    .padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 6)
    .frame(maxWidth: 720).frame(maxWidth: .infinity)
    .background(.regularMaterial)
    .onAppear { searchFocused = true }
    .task(id: search) { await runSearch(search) }
  }

  var searchNavigation: some View {
    HStack(spacing: 4) {
      Button {
        closeSearch()
        jump(to: searchOrigin)
      } label: {
        Label("返回查找前的阅读位置", systemImage: "arrow.uturn.backward")
          .frame(width: 44, height: 44)
      }
      .accessibilityIdentifier("reader.search.return")
      Spacer(minLength: 0)
      if let currentHit, let results {
        Button {
          searchFocused = false
          panel = .results
        } label: {
          HStack(spacing: 6) {
            Image(systemName: "list.bullet")
            Text("\(currentHit.id + 1) / \(results.hits.count)\(results.truncated ? "+" : "")")
              .monospacedDigit().lineLimit(1).minimumScaleFactor(0.75)
          }
          .frame(minWidth: 44, minHeight: 44)
          .contentShape(Rectangle())
        }
        .accessibilityLabel("查看查找结果")
        .accessibilityValue("第 \(currentHit.id + 1) 项，共 \(results.hits.count) 项")
        .accessibilityIdentifier("reader.search.results")
      } else if let searchFailure {
        Text(searchFailure).font(.footnote).foregroundStyle(.secondary)
      } else if !search.query.isEmpty {
        if results == nil {
          ProgressView().accessibilityLabel("正在查找")
        } else {
          Text("未找到匹配内容").font(.footnote).foregroundStyle(.secondary)
        }
      }
      Spacer(minLength: 0)
      Group {
        Button { moveHit(by: -1) } label: {
          Label("上一个匹配项", systemImage: "chevron.up").frame(width: 44, height: 44)
        }
        .accessibilityIdentifier("reader.search.previous")
        Button { moveHit(by: 1) } label: {
          Label("下一个匹配项", systemImage: "chevron.down").frame(width: 44, height: 44)
        }
        .accessibilityIdentifier("reader.search.next")
      }
      .disabled((results?.hits.count ?? 0) < 2)
    }
    .labelStyle(.iconOnly)
    .padding(.horizontal, 12)
    .frame(maxWidth: 720, minHeight: 48).frame(maxWidth: .infinity)
    .background(.regularMaterial)
  }

  var resultsPanel: some View {
    NavigationStack {
      ScrollViewReader { proxy in
        List(results?.hits ?? []) { hit in
          Button {
            hitIndex = hit.id
            panel = nil
          } label: {
            VStack(alignment: .leading, spacing: 4) {
              HStack(spacing: 6) {
                Text(fraction(at: hit.blockID).formatted(.percent.precision(.fractionLength(0))))
                  .font(.caption.monospacedDigit())
                if hit.id == hitIndex {
                  Image(systemName: "checkmark").font(.caption.bold())
                }
              }
              (Text(hit.leading) + Text(hit.excerpt).bold().foregroundColor(ShaftTheme.accent)
                + Text(hit.trailing))
                .foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(hit.id == hitIndex ? .isSelected : [])
          .id(hit.id)
        }
        .onAppear { proxy.scrollTo(hitIndex, anchor: .center) }
      }
      .navigationTitle(results?.truncated == true ? "前 2,000 项匹配" : "查找结果")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { Button("完成") { panel = nil } }
    }
  }

  func runSearch(_ request: NovelTextSearch) async {
    results = nil
    searchFailure = nil
    guard !request.query.isEmpty else { return }
    do {
      try await Task.sleep(for: .milliseconds(240))
      let content = blocks
      let worker = Task.detached(priority: .userInitiated) {
        try request.find(in: content)
      }
      let found = try await withTaskCancellationHandler {
        try await worker.value
      } onCancel: { worker.cancel() }
      try Task.checkCancellation()
      guard finding, search == request else { return }
      hitIndex = found.firstIndex(startingAt: searchOrigin) ?? 0
      results = found
    } catch {
      if !Task.isCancelled, finding, search == request { searchFailure = error.localizedDescription }
    }
  }

  func moveHit(by delta: Int) {
    guard let count = results?.hits.count, count > 0 else { return }
    searchFocused = false
    hitIndex = (hitIndex + delta + count) % count
  }

  func reveal(_ hit: NovelTextSearch.Hit, with proxy: ScrollViewProxy) {
    // Use the position within a paragraph so distant hits in a long TXT line also scroll.
    let anchor = UnitPoint(x: 0.5, y: hit.fractionInBlock)
    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
      proxy.scrollTo(hit.blockID, anchor: anchor)
    }
  }

  func closeSearch() {
    finding = false
    searchFocused = false
    results = nil
    searchFailure = nil
    search.query = ""
  }

  func highlighted(_ text: AttributedString, blockID: Int) -> AttributedString {
    guard let matches = results?.byBlock[blockID] else { return text }
    var highlighted = text
    for hit in matches {
      guard let range = Range<AttributedString.Index>(hit.range, in: highlighted) else { continue }
      let active = hit.id == hitIndex
      highlighted[range].backgroundColor = active
        ? Color(red: 0.68, green: 0.07, blue: 0.32) : Color(red: 1, green: 0.83, blue: 0.9)
      highlighted[range].foregroundColor = active ? Color.white : Color.black
    }
    return highlighted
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
  case kraft = "牛皮纸"
  case green = "淡绿"
  case dark = "深色"

  var id: Self { self }

  var background: Color {
    switch self {
    case .system: ShaftTheme.background
    case .light: .white
    case .sepia: Color(red: 0.97, green: 0.92, blue: 0.83)
    case .kraft: Color(red: 217 / 255, green: 196 / 255, blue: 155 / 255)
    case .green: Color(red: 199 / 255, green: 237 / 255, blue: 204 / 255)
    case .dark: Color(red: 0.07, green: 0.07, blue: 0.09)
    }
  }

  var foreground: Color {
    switch self {
    case .system: .primary
    case .light: Color(red: 0.14, green: 0.13, blue: 0.17)
    case .sepia: Color(red: 0.24, green: 0.17, blue: 0.11)
    case .kraft: Color(red: 63 / 255, green: 51 / 255, blue: 34 / 255)
    case .green: Color(red: 46 / 255, green: 58 / 255, blue: 47 / 255)
    case .dark: Color(red: 0.91, green: 0.88, blue: 0.95)
    }
  }
}

private enum ReaderTypeface: String, CaseIterable, Identifiable {
  case system = "系统默认"
  case serif = "衬线"
  case rounded = "圆体"
  case monospaced = "等宽"

  var id: Self { self }

  var design: Font.Design {
    switch self {
    case .system: .default
    case .serif: .serif
    case .rounded: .rounded
    case .monospaced: .monospaced
    }
  }
}

private enum ReaderFontWeight: String, CaseIterable, Identifiable {
  case light = "较细"
  case regular = "标准"
  case medium = "适中"
  case semibold = "较粗"
  case bold = "粗体"

  var id: Self { self }

  var weight: Font.Weight {
    switch self {
    case .light: .light
    case .regular: .regular
    case .medium: .medium
    case .semibold: .semibold
    case .bold: .bold
    }
  }
}
