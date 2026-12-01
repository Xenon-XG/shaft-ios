import ImageIO
import PixShaftCore
import SwiftUI
import Translation
import Vision

struct MangaTranslationView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  @Environment(DownloadStore.self) private var downloads
  @AppStorage("mangaSourceLanguage.v1") private var source = "ja"
  @AppStorage("mangaTargetLanguage.v1") private var target = "zh-Hans"

  let artworkID: Int64
  let pages: [ArtworkPage]
  @State private var page: Int
  @State private var documents: [Int: MangaTextPage] = [:]
  @State private var translated: [Int: [Int: String]] = [:]
  @State private var request: MangaTranslationRequest?
  @State private var ocrTask: Task<Void, Never>?
  @State private var completed = 0
  @State private var total = 0
  @State private var error: String?
  @State private var showingLanguages = false

  init(artworkID: Int64, pages: [ArtworkPage], firstPage: Int) {
    self.artworkID = artworkID
    self.pages = pages
    _page = State(initialValue: firstPage)
  }

  private var busy: Bool { ocrTask != nil || request != nil }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        if let request, !request.pages.isEmpty {
          ProgressView(value: Double(completed), total: Double(max(1, total))) {
            Text("翻译进度 \(completed) / \(total)")
          }
          .padding(.horizontal, 20)
          .padding(.top, 8)
        }
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            mangaPage
            if let error {
              Label(error, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            if let text = documents[page] {
              ForEach(text.lines) { line in
                VStack(alignment: .leading, spacing: 3) {
                  if let translation = translated[page]?[line.id] {
                    Text(translation).textSelection(.enabled)
                    Text(line.text).font(.footnote).foregroundStyle(.secondary)
                  } else {
                    Text(line.text).textSelection(.enabled)
                  }
                }
              }
              if text.lines.isEmpty {
                Text("这一页未识别到文字。").font(.footnote).foregroundStyle(.secondary)
              }
            }
          }
          .padding(12)
          .frame(maxWidth: 720)
          .frame(maxWidth: .infinity)
        }
        HStack {
          Button {
            page -= 1
            error = nil
          } label: {
            Label("上一页", systemImage: "chevron.left").labelStyle(.iconOnly)
          }
          .disabled(page == pages.startIndex)
          Spacer()
          Text("第 \(page + 1) / \(pages.count) 页").font(.subheadline.monospacedDigit())
          Spacer()
          Button {
            page += 1
            error = nil
          } label: {
            Label("下一页", systemImage: "chevron.right").labelStyle(.iconOnly)
          }
          .disabled(page == pages.index(before: pages.endIndex))
        }
        .padding(.horizontal, 24)
        .frame(minHeight: 50)
      }
      .background(ShaftTheme.background)
      .navigationTitle("漫画翻译")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭") { dismiss() }
        }
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            Button("识别本页文字") { recognize() }
            if #available(iOS 18.0, *) {
              Button("翻译本页") { start([page]) }
              if pages.count > 1 {
                Button("翻译本章") { start(Array(pages.indices)) }
              }
            }
            Button("语言设置") { showingLanguages = true }
          } label: {
            if busy {
              ProgressView().accessibilityLabel("正在处理")
            } else {
              Label("文字处理选项", systemImage: "character.bubble")
            }
          }
          .disabled(busy)
        }
      }
      .sheet(isPresented: $showingLanguages) { languages }
    }
    .onDisappear { ocrTask?.cancel() }
    .onChange(of: source) { _, _ in
      documents = [:]
      translated = [:]
    }
    .onChange(of: target) { _, _ in translated = [:] }
    .background {
      if #available(iOS 18.0, *), let request {
        MangaTranslationTask(
          request: request, read: readText,
          translated: { page, values in
            translated[page] = values
            completed += 1
          },
          finish: { result in
            if let result { error = result }
            self.request = nil
          }
        )
        .id(request.id)
      }
    }
  }

  private var mangaPage: some View {
    let item = pages[page]
    let ratio =
      documents[page].map { $0.size.width / $0.size.height }
      ?? CGFloat(item.width ?? 3) / CGFloat(max(1, item.height ?? 4))
    return Color.clear
      .aspectRatio(max(0.1, ratio), contentMode: .fit)
      .overlay {
        PixivImage(url: item.image, maxPixels: 2_000, label: "第 \(page + 1) 页", showsRetry: true)
        if let pageText = documents[page], let results = translated[page] {
          GeometryReader { geometry in
            ForEach(pageText.lines) { line in
              if let value = results[line.id] {
                Text(value)
                  .font(.caption2.bold())
                  .lineLimit(4)
                  .minimumScaleFactor(0.55)
                  .multilineTextAlignment(.center)
                  .padding(3)
                  .frame(width: max(40, line.bounds.width * geometry.size.width))
                  .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 5))
                  .position(
                    x: line.bounds.midX * geometry.size.width,
                    y: (1 - line.bounds.midY) * geometry.size.height
                  )
                  .accessibilityHidden(true)
              }
            }
          }
          .allowsHitTesting(false)
        }
      }
      .clipped()
  }

  private var languages: some View {
    NavigationStack {
      Form {
        Picker("识别语言", selection: $source) {
          ForEach(Self.languageList, id: \.identifier) { language in
            Text(language.name).tag(language.identifier)
          }
        }
        if #available(iOS 18.0, *) {
          Picker("翻译语言", selection: $target) {
            ForEach(Self.languageList, id: \.identifier) { language in
              Text(language.name).tag(language.identifier)
                .disabled(language.identifier == source)
            }
          }
        }
      }
      .navigationTitle("翻译语言")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("完成") { showingLanguages = false }
        }
      }
    }
  }

  private static let languageList = [
    MangaLanguage(identifier: "ja", name: "日语"),
    MangaLanguage(identifier: "zh-Hans", name: "简体中文"),
    MangaLanguage(identifier: "zh-Hant", name: "繁体中文"),
    MangaLanguage(identifier: "en", name: "英语"),
    MangaLanguage(identifier: "ko", name: "韩语"),
  ]

  private struct MangaLanguage {
    let identifier: String
    let name: String
  }

  private func recognize() {
    guard !busy else { return }
    error = nil
    let index = page
    ocrTask = Task {
      defer { ocrTask = nil }
      do {
        _ = try await readText(index)
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }

  private func start(_ pages: [Int]) {
    guard !busy else { return }
    guard source != target else {
      error = "识别语言和翻译语言必须不同。"
      return
    }
    error = nil
    completed = 0
    total = pages.count
    request = MangaTranslationRequest(pages: pages, source: source, target: target)
  }

  private func readText(_ index: Int) async throws -> MangaTextPage {
    if let cached = documents[index] { return cached }
    let pixivImage = pages[index]
    let data: Data
    if let files = try? await downloads.files(for: artworkID), files.indices.contains(index) {
      let file = files[index]
      data = try await Task.detached(priority: .utility) {
        try Data(contentsOf: file, options: .mappedIfSafe)
      }.value
    } else {
      data = try await session.client.image(
        at: pixivImage.original ?? pixivImage.image, route: preferences.imageRoute)
    }
    let language = source
    let task = Task.detached(priority: .userInitiated) {
      try MangaOCR.read(data, language: language)
    }
    let text = try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
    try Task.checkCancellation()
    guard source == language else { throw CancellationError() }
    documents[index] = text
    return text
  }
}

private struct MangaTranslationRequest {
  let id = UUID()
  let pages: [Int]
  let source: String
  let target: String
}

@available(iOS 18.0, *)
private struct MangaTranslationTask: View {
  let request: MangaTranslationRequest
  let read: @MainActor (Int) async throws -> MangaTextPage
  let translated: @MainActor (Int, [Int: String]) -> Void
  let finish: @MainActor (String?) -> Void

  var body: some View {
    Color.clear
      .translationTask(
        TranslationSession.Configuration(
          source: Locale.Language(identifier: request.source),
          target: Locale.Language(identifier: request.target))
      ) { session in
        do {
          try await session.prepareTranslation()
          for page in request.pages {
            try Task.checkCancellation()
            let text = try await read(page)
            let inputs = text.lines.map { line in
              TranslationSession.Request(sourceText: line.text, clientIdentifier: String(line.id))
            }
            var values: [Int: String] = [:]
            if !inputs.isEmpty {
              let outputs = try await session.translations(from: inputs)
              for response in outputs {
                if let key = response.clientIdentifier.flatMap(Int.init) {
                  values[key] = response.targetText
                }
              }
            }
            try Task.checkCancellation()
            await translated(page, values)
          }
          await finish(nil)
        } catch {
          if !Task.isCancelled { await finish(error.localizedDescription) }
        }
      }
      .allowsHitTesting(false)
      .accessibilityHidden(true)
  }
}

private struct MangaTextPage: Sendable {
  struct Line: Identifiable, Sendable {
    let id: Int
    let text: String
    let bounds: CGRect
  }
  let size: CGSize
  let lines: [Line]
}

private enum MangaOCR {
  static func read(_ data: Data, language: String) throws -> MangaTextPage {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: 2_800,
        ] as CFDictionary)
    else { throw PixivError.unexpectedResponse }
    try Task.checkCancellation()
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    let supported = try request.supportedRecognitionLanguages()
    guard let selected = supported.first(where: { $0 == language || $0.hasPrefix(language + "-") })
    else { throw RecognitionError.unsupportedLanguage }
    request.recognitionLanguages = [selected]
    request.usesLanguageCorrection = true
    try VNImageRequestHandler(cgImage: image, options: [:]).perform([request])
    try Task.checkCancellation()
    let lines = (request.results ?? []).enumerated().compactMap { index, observation in
      observation.topCandidates(1).first.map {
        MangaTextPage.Line(id: index, text: $0.string, bounds: observation.boundingBox)
      }
    }
    return MangaTextPage(size: CGSize(width: image.width, height: image.height), lines: lines)
  }

  private enum RecognitionError: LocalizedError {
    case unsupportedLanguage
    var errorDescription: String? { "这台设备暂不支持所选的文字识别语言。" }
  }
}
