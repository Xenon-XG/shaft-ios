import CoreImage
import CoreImage.CIFilterBuiltins
import ImageIO
import PixShaftCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Vision

struct ArtworkEditorView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  let url: URL
  let filename: String
  var localFile: URL? = nil
  @State private var source: Data?
  @State private var preview: UIImage?
  @State private var adjustments = ArtworkAdjustments()
  @State private var loading = true
  @State private var rendering = false
  @State private var loadError: String?
  @State private var renderError: String?
  @State private var exportError: String?
  @State private var exportFile: BinaryExportFile?
  @State private var isExporting = false
  @State private var preparation: Task<Void, Never>?
  @State private var retry = 0

  private struct PreviewRequest: Hashable {
    let sourceReady: Bool
    let retry: Int
    let adjustments: ArtworkAdjustments
  }

  var body: some View {
    NavigationStack {
      GeometryReader { geometry in
        if source == nil {
          previewImage
        } else if geometry.size.width > geometry.size.height && geometry.size.width >= 620 {
          HStack(spacing: 0) {
            previewImage.frame(width: geometry.size.width * 0.48)
            Divider()
            settings
          }
        } else {
          VStack(spacing: 0) {
            previewImage.frame(height: min(360, geometry.size.height * 0.37))
            Divider()
            settings
          }
        }
      }
      .background(ShaftTheme.background)
      .navigationTitle("编辑图片")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
        }
        ToolbarItem(placement: .confirmationAction) {
          if preparation != nil {
            ProgressView().accessibilityLabel("正在导出 PNG")
          } else {
            Button("导出 PNG", systemImage: "square.and.arrow.up") { export() }
              .labelStyle(.iconOnly)
              .disabled(preview == nil || rendering || renderError != nil)
          }
        }
      }
    }
    .task(id: retry) { await load() }
    .task(id: PreviewRequest(sourceReady: source != nil, retry: retry, adjustments: adjustments)) {
      await updatePreview()
    }
    .fileExporter(
      isPresented: $isExporting, document: exportFile, contentType: .png,
      defaultFilename: filename + (adjustments.removeBackground ? "-cutout" : "-edited")
    ) { result in
      if case .failure(let error) = result { exportError = error.localizedDescription }
      exportFile = nil
    }
    .alert(
      "导出失败",
      isPresented: Binding(get: { exportError != nil }, set: { if !$0 { exportError = nil } })
    ) {
      Button("好", role: .cancel) {}
    } message: {
      Text(exportError ?? "")
    }
    .onDisappear { preparation?.cancel() }
  }

  private var previewImage: some View {
    ZStack(alignment: .bottomTrailing) {
      ShaftTheme.surface
      if let preview {
        Image(uiImage: preview)
          .resizable()
          .scaledToFit()
          .padding(12)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .accessibilityLabel("图片预览")
      } else if let loadError {
        ShaftStatus(title: "无法读取图片", icon: "photo.badge.exclamationmark", message: loadError) {
          retry += 1
        }
      } else if loading || rendering {
        ProgressView("准备图片…")
          .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      if preview != nil, rendering {
        ProgressView()
          .padding(8)
          .background(.regularMaterial, in: Circle())
          .padding(12)
          .accessibilityLabel("更新预览")
      }
    }
  }

  private var settings: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 12) {
        if let renderError {
          Label(renderError, systemImage: "exclamationmark.triangle").font(.footnote)
        }
        controls
      }
      .padding(20).frame(maxWidth: 640).frame(maxWidth: .infinity)
    }
  }

  private var controls: some View {
    VStack(alignment: .leading, spacing: 14) {
      Picker("滤镜", selection: $adjustments.preset) {
        ForEach(ArtworkAdjustments.Preset.allCases, id: \.self) { preset in
          Text(preset.rawValue).tag(preset)
        }
      }
      .pickerStyle(.menu)
      if adjustments.preset != .original {
        adjustment("滤镜强度", value: $adjustments.strength, in: 0...1)
      }
      adjustment("曝光", value: $adjustments.exposure, in: -1.5...1.5)
      adjustment("对比度", value: $adjustments.contrast, in: -0.5...0.5)
      adjustment("饱和度", value: $adjustments.saturation, in: -1...1)
      adjustment("色温", value: $adjustments.warmth, in: -1...1)
      Toggle(isOn: $adjustments.removeBackground) {
        Label("抠出主体", systemImage: "scissors")
      }
      Button("重置调整", systemImage: "arrow.counterclockwise") { adjustments = ArtworkAdjustments() }
        .frame(minHeight: 44)
        .disabled(adjustments == ArtworkAdjustments())
    }
    .disabled(preparation != nil)
  }

  private func adjustment(
    _ title: String, value: Binding<Double>, in range: ClosedRange<Double>
  ) -> some View {
    let amount = value.wrappedValue.formatted(.number.precision(.fractionLength(2)))
    return VStack(alignment: .leading, spacing: 2) {
      HStack(alignment: .firstTextBaseline) {
        Text(title).font(.subheadline.weight(.medium))
        Spacer()
        Text(amount).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
      }
      .accessibilityHidden(true)
      Slider(value: value, in: range, step: 0.01)
        .accessibilityLabel(title).accessibilityValue(amount)
    }
  }

  private func load() async {
    loading = true
    source = nil
    preview = nil
    loadError = nil
    defer { if !Task.isCancelled { loading = false } }
    do {
      if let localFile, let saved = await Task.detached(priority: .userInitiated, operation: {
        try? Data(contentsOf: localFile, options: .mappedIfSafe)
      }).value {
        try Task.checkCancellation()
        source = saved
        return
      }
      let loaded = try await session.client.image(at: url, route: preferences.imageRoute)
      try Task.checkCancellation()
      source = loaded
    } catch {
      if !Task.isCancelled { loadError = error.localizedDescription }
    }
  }

  private func updatePreview() async {
    guard let source else { return }
    rendering = true
    renderError = nil
    let selected = adjustments
    defer { if !Task.isCancelled { rendering = false } }
    do {
      try await Task.sleep(for: .milliseconds(120))
      let image = try await ArtworkImageProcessor.render(source, with: selected, maxPixels: 1_200)
      try Task.checkCancellation()
      preview = UIImage(cgImage: image.value)
    } catch {
      if !Task.isCancelled { renderError = error.localizedDescription }
    }
  }

  private func export() {
    guard let source, preparation == nil else { return }
    let selected = adjustments
    preparation = Task {
      defer { preparation = nil }
      do {
        let image = try await ArtworkImageProcessor.render(source, with: selected, maxPixels: 4_800)
        let png = try await ArtworkImageProcessor.png(image)
        try Task.checkCancellation()
        exportFile = BinaryExportFile(data: png)
        isExporting = true
      } catch {
        if !Task.isCancelled { exportError = error.localizedDescription }
      }
    }
  }
}

private struct ArtworkAdjustments: Hashable, Sendable {
  enum Preset: String, CaseIterable, Sendable {
    case original = "原始"
    case film = "胶片"
    case vivid = "鲜艳"
    case matte = "哑光"
    case monochrome = "黑白"
    case nostalgic = "复古"
    case warm = "暖色"

    var filter: CIFilter? {
      switch self {
      case .original: nil
      case .film: CIFilter.photoEffectProcess()
      case .vivid: CIFilter.photoEffectChrome()
      case .matte: CIFilter.photoEffectFade()
      case .monochrome: CIFilter.photoEffectNoir()
      case .nostalgic: CIFilter.photoEffectTransfer()
      case .warm: CIFilter.photoEffectInstant()
      }
    }
  }

  var preset = Preset.original
  var strength = 1.0
  var exposure = 0.0
  var contrast = 0.0
  var saturation = 0.0
  var warmth = 0.0
  var removeBackground = false
}

private enum ArtworkImageProcessor {
  struct Image: @unchecked Sendable { let value: CGImage }

  private static let context = CIContext(options: [.cacheIntermediates: false])

  static func render(_ data: Data, with adjustments: ArtworkAdjustments, maxPixels: Int)
    async throws -> Image
  {
    let task = Task.detached(priority: .userInitiated) {
      guard let source = CGImageSourceCreateWithData(data as CFData, nil),
        let decoded = CGImageSourceCreateThumbnailAtIndex(
          source, 0,
          [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
            kCGImageSourceShouldCacheImmediately: true,
          ] as CFDictionary)
      else { throw ProcessingError.invalidImage }
      try Task.checkCancellation()
      var result = adjusted(CIImage(cgImage: decoded), with: adjustments)
      if adjustments.removeBackground {
        result = try cutOut(decoded, from: result)
      }
      try Task.checkCancellation()
      guard let output = context.createCGImage(result, from: result.extent)
      else { throw ProcessingError.invalidImage }
      return Image(value: output)
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private static func adjusted(_ source: CIImage, with adjustments: ArtworkAdjustments) -> CIImage {
    var result = source
    if let filter = adjustments.preset.filter, adjustments.strength > 0 {
      filter.setValue(source, forKey: kCIInputImageKey)
      if let filtered = filter.outputImage {
        let intensity = CIFilter.dissolveTransition()
        intensity.inputImage = source
        intensity.targetImage = filtered
        intensity.time = Float(adjustments.strength)
        result = intensity.outputImage ?? source
      }
    }
    if adjustments.exposure != 0 {
      let exposure = CIFilter.exposureAdjust()
      exposure.inputImage = result
      exposure.ev = Float(adjustments.exposure)
      result = exposure.outputImage ?? result
    }
    if adjustments.contrast != 0 || adjustments.saturation != 0 {
      let colors = CIFilter.colorControls()
      colors.inputImage = result
      colors.contrast = Float(1 + adjustments.contrast)
      colors.saturation = Float(1 + adjustments.saturation)
      result = colors.outputImage ?? result
    }
    if adjustments.warmth != 0 {
      let temperature = CIFilter.temperatureAndTint()
      temperature.inputImage = result
      temperature.neutral = CIVector(x: 6_500, y: 0)
      temperature.targetNeutral = CIVector(x: 6_500 - adjustments.warmth * 2_000, y: 0)
      result = temperature.outputImage ?? result
    }
    return result.cropped(to: source.extent)
  }

  private static func cutOut(_ source: CGImage, from image: CIImage) throws -> CIImage {
    let request = VNGenerateForegroundInstanceMaskRequest()
    let handler = VNImageRequestHandler(cgImage: source, options: [:])
    try handler.perform([request])
    guard let foreground = request.results?.first, !foreground.allInstances.isEmpty
    else { throw ProcessingError.noSubject }
    try Task.checkCancellation()
    let pixels = try foreground.generateScaledMaskForImage(
      forInstances: foreground.allInstances, from: handler)
    let blend = CIFilter.blendWithMask()
    blend.inputImage = image
    blend.backgroundImage = CIImage(color: CIColor(red: 0, green: 0, blue: 0, alpha: 0))
      .cropped(to: image.extent)
    blend.maskImage = CIImage(cvPixelBuffer: pixels)
    guard let result = blend.outputImage else { throw ProcessingError.noSubject }
    return result.cropped(to: image.extent)
  }

  static func png(_ image: Image) async throws -> Data {
    let task = Task.detached(priority: .userInitiated) {
      let data = NSMutableData()
      guard
        let destination = CGImageDestinationCreateWithData(
          data as CFMutableData, UTType.png.identifier as CFString, 1, nil)
      else { throw ProcessingError.invalidImage }
      CGImageDestinationAddImage(destination, image.value, nil)
      guard CGImageDestinationFinalize(destination) else { throw ProcessingError.invalidImage }
      return data as Data
    }
    return try await withTaskCancellationHandler {
      try await task.value
    } onCancel: {
      task.cancel()
    }
  }

  private enum ProcessingError: LocalizedError {
    case invalidImage
    case noSubject

    var errorDescription: String? {
      switch self {
      case .invalidImage: "无法处理这张图片。"
      case .noSubject: "未找到可抠出的主体。"
      }
    }
  }
}

struct ReverseArtworkSearchView: View {
  @Environment(\.dismiss) private var dismiss
  let url: URL
  @State private var search: SearchPage?

  private struct SearchPage: Identifiable {
    let url: URL
    var id: URL { url }
  }

  var body: some View {
    NavigationStack {
      List {
        Section {
          provider("SauceNAO", host: "saucenao.com", path: "/search.php")
          provider("TinEye", host: "tineye.com", path: "/search")
          provider("IQDB", host: "iqdb.org", path: "/")
          Button("Ascii2D") { search = SearchPage(url: URL(string: "https://ascii2d.net/")!) }
        } footer: {
          Text("选择服务后会打开其网页。网页要求上传时，可以从查看器导出图片后选择文件。")
        }
        Section {
          Button("复制图片链接", systemImage: "doc.on.doc") { UIPasteboard.general.url = url }
        }
      }
      .navigationTitle("以图搜图")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
        }
      }
      .sheet(item: $search) { page in ServiceBrowser(url: page.url) { search = nil } }
    }
  }

  private func provider(_ name: String, host: String, path: String) -> some View {
    Button(name) {
      var components = URLComponents()
      components.scheme = "https"
      components.host = host
      components.path = path
      components.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
      if let url = components.url { search = SearchPage(url: url) }
    }
  }
}
