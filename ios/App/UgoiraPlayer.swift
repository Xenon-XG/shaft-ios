import ImageIO
import Photos
import PixShaftCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct UgoiraPlayer: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(\.scenePhase) private var scenePhase
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  let artwork: Artwork
  @State private var animation: UgoiraAnimation?
  @State private var originalAnimation: UgoiraAnimation?
  @State private var smoothed: UgoiraAnimation?
  @State private var smoothingFactor = 1
  @State private var displayedFactor = 1
  @State private var interpolation: Task<Void, Never>?
  @State private var interpolationProgress = 0.0
  @State private var interpolationError: String?
  @State private var cache = UgoiraImageCache()
  @State private var offset = 0.0
  @State private var playingSince: Date?
  @State private var rate = 1.0
  @State private var marks: Set<Int> = []
  @State private var clipStart: Int?
  @State private var clipEnd: Int?
  @State private var retry = 0
  @State private var failure: String?
  @State private var exportFailure: String?
  @State private var export: FrameExport?
  @State private var isExporting = false
  @State private var savedMovie = false
  @State private var preparation: Task<Void, Never>?

  var body: some View {
    NavigationStack {
      Group {
        if let animation {
          TimelineView(.animation(minimumInterval: 1.0 / 60, paused: playingSince == nil)) {
            context in
            let index = currentIndex(animation, date: context.date)
            VStack(spacing: 0) {
              artworkFrame(animation.frames[index], index: index)
              playerControls(animation, at: index)
            }
          }
        } else if let failure {
          ShaftStatus(title: "无法加载动图", icon: "film", message: failure) { retry += 1 }
        } else {
          ProgressView("加载动图…")
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(.black)
      .navigationTitle(artwork.title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Button("关闭") { dismiss() }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
          if (originalAnimation?.frames.count ?? 0) > 1 {
            interpolationMenu
          }
          if preparation != nil {
            ProgressView().accessibilityLabel("正在生成文件")
          } else if let animation {
            exportMenu(animation)
          }
        }
      }
    }
    .preferredColorScheme(.dark)
    .task(id: retry) { await load() }
    .onChange(of: scenePhase) { _, phase in
      if phase != .active, let animation { pause(animation) }
    }
    .onDisappear {
      if let animation { pause(animation) }
      preparation?.cancel()
      interpolation?.cancel()
    }
    .fileExporter(
      isPresented: $isExporting, document: export?.document,
      contentType: export?.type ?? .data, defaultFilename: export?.filename
    ) { result in
      if case .failure(let error) = result { exportFailure = error.localizedDescription }
      export = nil
    }
    .alert(
      "补帧失败",
      isPresented: Binding(
        get: { interpolationError != nil }, set: { if !$0 { interpolationError = nil } })
    ) {
      Button("好", role: .cancel) { interpolationError = nil }
    } message: {
      Text(interpolationError ?? "")
    }
    .alert("视频已存到照片", isPresented: $savedMovie) {
      Button("好", role: .cancel) {}
    }
    .alert(
      "导出失败",
      isPresented: Binding(
        get: { exportFailure != nil }, set: { if !$0 { exportFailure = nil } }
      )
    ) {
      Button("好", role: .cancel) { exportFailure = nil }
    } message: {
      Text(exportFailure ?? "")
    }
  }

  @ViewBuilder
  private func artworkFrame(_ frame: UgoiraFrame, index: Int) -> some View {
    Group {
      if let image = cache.image(at: index, frame: frame) {
        Image(uiImage: image)
          .resizable()
          .scaledToFit()
      } else {
        Label("这一帧无法显示", systemImage: "exclamationmark.triangle")
          .font(.subheadline)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .accessibilityLabel("动图帧 \(index + 1)")
  }

  private func playerControls(_ animation: UgoiraAnimation, at index: Int) -> some View {
    VStack(spacing: 8) {
      if interpolation != nil {
        ProgressView(value: interpolationProgress) { Text("计算补帧…") }
      }
      HStack {
        Text("第 \(index + 1) / \(animation.frames.count) 帧")
          .font(ShaftTheme.body(13, relativeTo: .footnote))
          .monospacedDigit()
        Spacer()
        Text("\(Int((animation.frames[index].duration * 1000).rounded())) ms")
          .font(.footnote.monospacedDigit())
      }
      Slider(
        value: Binding(
          get: { Double(index) }, set: { seek(to: Int($0), in: animation) }
        ), in: 0...Double(max(1, animation.frames.count - 1)), step: 1
      )
      .disabled(animation.frames.count <= 1)
      .accessibilityLabel("帧位置")

      HStack(spacing: 12) {
        Button {
          seek(to: max(0, currentIndex(animation) - 1), in: animation)
        } label: {
          Label("上一帧", systemImage: "backward.frame")
            .labelStyle(.iconOnly)
            .frame(minWidth: 44, minHeight: 48)
        }
        Button {
          if playingSince != nil { pause(animation) } else { playingSince = Date() }
        } label: {
          Label(
            playingSince == nil ? "播放" : "暂停",
            systemImage: playingSince == nil ? "play.fill" : "pause.fill"
          )
          .labelStyle(.iconOnly)
          .frame(minWidth: 52, minHeight: 48)
        }
        .buttonStyle(.borderedProminent)
        Button {
          seek(to: min(animation.frames.count - 1, currentIndex(animation) + 1), in: animation)
        } label: {
          Label("下一帧", systemImage: "forward.frame")
            .labelStyle(.iconOnly)
            .frame(minWidth: 44, minHeight: 48)
        }
        Menu {
          ForEach([0.25, 0.5, 1, 1.5, 2], id: \.self) { newRate in
            Button(label(for: newRate)) {
              let wasPlaying = playingSince != nil
              pause(animation)
              rate = newRate
              if wasPlaying { playingSince = Date() }
            }
          }
        } label: {
          Text(label(for: rate)).frame(minWidth: 44, minHeight: 48)
        }
      }

      HStack(spacing: 14) {
        Button {
          let current = currentIndex(animation)
          seek(to: current, in: animation)
          if marks.contains(current) { marks.remove(current) } else { marks.insert(current) }
        } label: {
          Label(
            marks.contains(index) ? "取消标记" : "标记",
            systemImage: marks.contains(index) ? "bookmark.fill" : "bookmark"
          )
          .frame(minHeight: 48)
        }
        if !marks.isEmpty {
          Menu {
            ForEach(marks.sorted(), id: \.self) { mark in
              Button("第 \(mark + 1) 帧") { seek(to: mark, in: animation) }
            }
            Button("清空标记", role: .destructive) { marks.removeAll() }
          } label: {
            Text("已标记 \(marks.count) 帧").frame(minHeight: 48)
          }
        }
      }
      if let clipStart, let clipEnd {
        Text("片段 · 第 \(clipStart + 1)–\(clipEnd + 1) 帧")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
    }
    .padding(.horizontal, 20)
    .padding(.top, 12)
    .frame(maxWidth: 680)
  }

  private func exportMenu(_ animation: UgoiraAnimation) -> some View {
    Menu {
      Button("导出当前帧") {
        let index = currentIndex(animation)
        seek(to: index, in: animation)
        let frame = animation.frames[index]
        let ext = (frame.name as NSString).pathExtension
        export = FrameExport(
          document: BinaryExportFile(data: frame.data),
          type: UTType(filenameExtension: ext) ?? .data,
          filename: "pixiv-\(artwork.id)-frame-\(index + 1)")
        isExporting = true
      }
      Button("导出 GIF") { prepareExport(animation.frames, as: .gif, suffix: "") }
      Button("导出 MP4") { prepareExport(animation.frames, as: .mpeg4Movie, suffix: "") }
      Button("将 MP4 存到照片") {
        prepareExport(animation.frames, as: .mpeg4Movie, suffix: "", saveToPhotos: true)
      }
      if animation.frames.count > 1 {
        Section("片段") {
          Button("当前帧设为起点") {
            let index = currentIndex(animation)
            seek(to: index, in: animation)
            clipStart = index
            if let clipEnd, clipEnd < index { self.clipEnd = nil }
          }
          Button("当前帧设为终点") {
            let index = currentIndex(animation)
            seek(to: index, in: animation)
            clipEnd = index
            if let clipStart, clipStart > index { self.clipStart = nil }
          }
          if let start = clipStart, let end = clipEnd, start < end {
            Button("导出片段 GIF") {
              prepareExport(
                Array(animation.frames[start...end]), as: .gif, suffix: "-\(start + 1)-\(end + 1)")
            }
            Button("导出片段 MP4") {
              prepareExport(
                Array(animation.frames[start...end]), as: .mpeg4Movie,
                suffix: "-\(start + 1)-\(end + 1)")
            }
            Button("将片段 MP4 存到照片") {
              prepareExport(
                Array(animation.frames[start...end]), as: .mpeg4Movie,
                suffix: "-\(start + 1)-\(end + 1)", saveToPhotos: true)
            }
            Button("清除片段") {
              clipStart = nil
              clipEnd = nil
            }
          }
        }
      }
    } label: {
      Label("导出", systemImage: "square.and.arrow.up")
    }
  }

  private func currentIndex(_ animation: UgoiraAnimation, date: Date = Date()) -> Int {
    animation.frameIndex(at: playbackTime(date))
  }

  private func playbackTime(_ now: Date) -> TimeInterval {
    offset + (playingSince.map { max(0, now.timeIntervalSince($0)) * rate } ?? 0)
  }

  private func pause(_ animation: UgoiraAnimation) {
    if playingSince != nil {
      offset = playbackTime(Date()).truncatingRemainder(dividingBy: animation.duration)
      playingSince = nil
    }
  }

  private func seek(to index: Int, in animation: UgoiraAnimation) {
    playingSince = nil
    offset = animation.startTime(for: index)
  }

  private func label(for rate: Double) -> String {
    rate.formatted(.number.precision(.fractionLength(0...2))) + "×"
  }

  private func load() async {
    failure = nil
    do {
      let loaded = try await session.request { access in
        try await session.client.animation(
          for: artwork, access: access, route: preferences.imageRoute)
      }
      try Task.checkCancellation()
      cache.removeAll()
      offset = 0
      playingSince = scenePhase == .active ? Date() : nil
      animation = loaded
      originalAnimation = loaded
    } catch {
      if !Task.isCancelled { failure = error.localizedDescription }
    }
  }

  private var interpolationMenu: some View {
    Menu {
      if interpolation != nil {
        Button("取消补帧") { interpolation?.cancel() }
      } else {
        if let originalAnimation {
          Button("原始帧") {
            replacePlayback(with: originalAnimation)
            displayedFactor = 1
          }
          .disabled(displayedFactor == 1)
        }
        Button("2× 补帧") { smooth(factor: 2) }.disabled(displayedFactor == 2)
        Button("4× 补帧") { smooth(factor: 4) }.disabled(displayedFactor == 4)
      }
    } label: {
      Label(
        displayedFactor == 1 ? "补帧" : "\(displayedFactor)× 补帧", systemImage: "wand.and.sparkles")
    }
  }

  private func smooth(factor: Int) {
    guard interpolation == nil, let originalAnimation else { return }
    if smoothingFactor == factor, let smoothed {
      replacePlayback(with: smoothed)
      displayedFactor = factor
      return
    }
    interpolationProgress = 0
    interpolationError = nil
    interpolation = Task {
      defer { interpolation = nil }
      let render = Task.detached(priority: .userInitiated) {
        try UgoiraInterpolation.interpolate(originalAnimation, factor: factor) { fraction in
          Task { @MainActor in
            if interpolation != nil { interpolationProgress = fraction }
          }
        }
      }
      do {
        let result = try await withTaskCancellationHandler {
          try await render.value
        } onCancel: {
          render.cancel()
        }
        try Task.checkCancellation()
        guard result.frames.count > originalAnimation.frames.count else {
          interpolationError = "原始帧间隔过短，无需生成补充帧。"
          return
        }
        smoothed = result
        smoothingFactor = factor
        replacePlayback(with: result)
        displayedFactor = factor
      } catch {
        if !Task.isCancelled { interpolationError = error.localizedDescription }
      }
    }
  }

  private func replacePlayback(with updated: UgoiraAnimation) {
    guard let previous = animation else { return }
    let wasPlaying = playingSince != nil
    pause(previous)
    marks = Set(marks.map { updated.frameIndex(at: previous.startTime(for: $0) + 0.0001) })
    clipStart = clipStart.map { updated.frameIndex(at: previous.startTime(for: $0) + 0.0001) }
    clipEnd = clipEnd.map {
      let end = previous.startTime(for: $0) + previous.frames[$0].duration
      return updated.frameIndex(at: max(0, end - 0.0001))
    }
    cache.removeAll()
    animation = updated
    if wasPlaying { playingSince = Date() }
  }

  private func prepareExport(
    _ frames: [UgoiraFrame], as type: UTType, suffix: String, saveToPhotos: Bool = false
  ) {
    guard preparation == nil else { return }
    if let animation { pause(animation) }
    preparation = Task {
      defer { preparation = nil }
      let encoder = Task.detached(priority: .userInitiated) {
        if type == .gif { return try UgoiraGIF.encode(frames) }
        let destination = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        defer { try? FileManager.default.removeItem(at: destination) }
        try await UgoiraVideo.encode(frames, to: destination)
        return try Data(contentsOf: destination, options: .mappedIfSafe)
      }
      do {
        let data = try await withTaskCancellationHandler {
          try await encoder.value
        } onCancel: {
          encoder.cancel()
        }
        try Task.checkCancellation()
        if saveToPhotos {
          let output = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
          defer { try? FileManager.default.removeItem(at: output) }
          try await Task.detached(priority: .utility) { try data.write(to: output) }.value
          try Task.checkCancellation()
          try await PhotoLibraryExport.save([output], resourceType: .video)
          savedMovie = true
        } else {
          export = FrameExport(
            document: BinaryExportFile(data: data), type: type,
            filename: "pixiv-\(artwork.id)\(suffix)")
          isExporting = true
        }
      } catch {
        if !Task.isCancelled { exportFailure = error.localizedDescription }
      }
    }
  }

  private struct FrameExport {
    let document: BinaryExportFile
    let type: UTType
    let filename: String
  }
}

private final class UgoiraImageCache {
  private let images = NSCache<NSNumber, UIImage>()

  init() { images.totalCostLimit = 48 * 1024 * 1024 }

  func image(at index: Int, frame: UgoiraFrame) -> UIImage? {
    let key = NSNumber(value: index)
    if let image = images.object(forKey: key) { return image }
    guard let source = CGImageSourceCreateWithData(frame.data as CFData, nil),
      let decoded = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: 1200,
          kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    else { return nil }
    let image = UIImage(cgImage: decoded)
    images.setObject(image, forKey: key, cost: decoded.bytesPerRow * decoded.height)
    return image
  }

  func removeAll() { images.removeAllObjects() }
}

private enum UgoiraGIF {
  static func encode(_ frames: [UgoiraFrame]) throws -> Data {
    let data = NSMutableData()
    guard
      let destination = CGImageDestinationCreateWithData(
        data as CFMutableData, UTType.gif.identifier as CFString, frames.count, nil
      )
    else { throw ImageExportError.encodingFailed }
    CGImageDestinationSetProperties(
      destination,
      [
        kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
      ] as CFDictionary)
    for frame in frames {
      try Task.checkCancellation()
      try autoreleasepool {
        guard let source = CGImageSourceCreateWithData(frame.data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
        else { throw ImageExportError.encodingFailed }
        let duration = max(0.02, frame.duration)
        CGImageDestinationAddImage(
          destination, image,
          [
            kCGImagePropertyGIFDictionary: [
              kCGImagePropertyGIFUnclampedDelayTime: duration,
              kCGImagePropertyGIFDelayTime: duration,
            ]
          ] as CFDictionary)
      }
    }
    guard CGImageDestinationFinalize(destination) else { throw ImageExportError.encodingFailed }
    return data as Data
  }
}

private enum ImageExportError: LocalizedError {
  case encodingFailed
  var errorDescription: String? { "无法将动图帧编码为 GIF。" }
}
