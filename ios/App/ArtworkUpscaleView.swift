import ImageIO
import PixShaftCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct ArtworkUpscaleView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  let url: URL
  let filename: String
  @State private var factor = 2
  @State private var result: UIImage?
  @State private var original: UIImage?
  @State private var showsOriginal = false
  @State private var running: Task<Void, Never>?
  @State private var progress = 0.0
  @State private var error: String?
  @State private var exportFile: BinaryExportFile?
  @State private var exportFilename = ""
  @State private var exporting = false

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          preview
          if running != nil {
            ProgressView(value: progress) { Text("正在设备上放大") }
            Button("取消放大") { running?.cancel() }
          }
          if let error {
            Label(error, systemImage: "exclamationmark.triangle")
              .font(.footnote)
              .foregroundStyle(.secondary)
          }
          if result != nil {
            Toggle("显示处理前的图片", isOn: $showsOriginal)
          }
          Picker("放大倍率", selection: $factor) {
            Text("2×").tag(2)
            Text("4×").tag(4)
          }
          .pickerStyle(.segmented)
          .disabled(running != nil)
          Button("开始放大") { upscale() }
            .buttonStyle(ShaftPrimaryButton())
            .disabled(running != nil)
          Text("使用 Real-ESRGAN 在设备上处理，输出最长边为 3072 像素。")
            .font(.footnote)
            .foregroundStyle(ShaftTheme.muted)
        }
        .padding(20)
        .frame(maxWidth: 640)
        .frame(maxWidth: .infinity)
      }
      .background(ShaftTheme.background)
      .navigationTitle("AI 超分辨率")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          if exportFile != nil {
            Button("导出 PNG") { exporting = true }.disabled(running != nil)
          }
        }
      }
    }
    .fileExporter(
      isPresented: $exporting, document: exportFile, contentType: .png,
      defaultFilename: exportFilename
    ) { result in
      if case .failure(let error) = result { self.error = error.localizedDescription }
    }
    .onDisappear { running?.cancel() }
  }

  private var preview: some View {
    ZStack {
      ShaftTheme.surface
      if let image = showsOriginal ? original : result {
        Image(uiImage: image)
          .resizable()
          .scaledToFit()
          .accessibilityLabel(showsOriginal ? "原始图片" : "放大后的图片")
      } else {
        PixivImage(url: url, maxPixels: 800, label: "原始图片", showsRetry: true)
      }
    }
    .frame(height: 300)
    .clipShape(RoundedRectangle(cornerRadius: 22))
  }

  private func upscale() {
    guard running == nil else { return }
    guard let model = Bundle.main.url(forResource: "RealESRGAN2x", withExtension: "mlmodelc")
    else {
      error = "此构建缺少 Real-ESRGAN 模型。"
      return
    }
    let multiplier = factor
    let route = preferences.imageRoute
    error = nil
    progress = 0
    running = Task {
      defer { running = nil }
      do {
        let data = try await session.client.image(at: url, route: route)
        try Task.checkCancellation()
        let inference = Task.detached(priority: .userInitiated) {
          let source = try Self.decode(data, maxPixels: 3_072 / multiplier)
          let expanded = try ImageUpscaler.upscale(source, modelURL: model, factor: multiplier) {
            fraction in
            Task { @MainActor in
              if running != nil { progress = fraction }
            }
          }
          try Task.checkCancellation()
          let data = try Self.encode(expanded)
          return ResultImage(source: source, expanded: expanded, png: data)
        }
        let output = try await withTaskCancellationHandler {
          try await inference.value
        } onCancel: {
          inference.cancel()
        }
        try Task.checkCancellation()
        original = UIImage(cgImage: output.source)
        result = UIImage(cgImage: output.expanded)
        exportFile = BinaryExportFile(data: output.png)
        exportFilename = filename + "-esrgan-\(multiplier)x"
        showsOriginal = false
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }

  private struct ResultImage: @unchecked Sendable {
    let source: CGImage
    let expanded: CGImage
    let png: Data
  }

  nonisolated private static func decode(_ data: Data, maxPixels: Int) throws -> CGImage {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ] as CFDictionary)
    else { throw PixivError.unexpectedResponse }
    return image
  }

  nonisolated private static func encode(_ image: CGImage) throws -> Data {
    let data = NSMutableData()
    guard
      let writer = CGImageDestinationCreateWithData(
        data as CFMutableData, UTType.png.identifier as CFString, 1, nil)
    else { throw PixivError.unexpectedResponse }
    CGImageDestinationAddImage(writer, image, nil)
    guard CGImageDestinationFinalize(writer) else { throw PixivError.unexpectedResponse }
    return data as Data
  }
}
