import ImageIO
import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

struct WallpaperView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(SessionStore.self) private var session
  @Environment(DownloadStore.self) private var downloads
  @Environment(AppPreferences.self) private var preferences
  @Environment(\.dynamicTypeSize) private var typeSize
  let artworkID: Int64
  let url: URL?
  let pageCount: Int
  @State private var pageIndex: Int
  @State private var choosePage = false
  @State private var image: UIImage?
  @State private var crop = WallpaperCrop()
  @State private var landscape = false
  private let screenPixels = UIScreen.main.nativeBounds.size
  @State private var retry = 0
  @State private var loadError: String?
  @State private var saving: Task<Void, Never>?
  @State private var file: BinaryExportFile?
  @State private var exporting = false
  @State private var result: String?
  @GestureState private var drag = CGSize.zero
  @GestureState private var pinch = 1.0

  init(artworkID: Int64, pageIndex: Int, url: URL? = nil, pageCount: Int = 1) {
    self.artworkID = artworkID
    self.url = url
    self.pageCount = pageCount
    _pageIndex = State(initialValue: pageIndex)
  }

  private struct LoadKey: Hashable {
    let page: Int
    let retry: Int
  }

  private var pixels: CGSize {
    let short = min(screenPixels.width, screenPixels.height)
    let long = max(screenPixels.width, screenPixels.height)
    return landscape ? CGSize(width: long, height: short) : CGSize(width: short, height: long)
  }

  var body: some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 14) {
          if let image, let source = image.cgImage {
            let size = CGSize(width: source.width, height: source.height)
            GeometryReader { bounds in
              let fit = min(bounds.size.width / pixels.width, bounds.size.height / pixels.height)
              let canvas = CGSize(width: pixels.width * fit, height: pixels.height * fit)
              preview(image: image, size: size, canvas: canvas)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(height: landscape ? 220 : 330)
            Picker("壁纸方向", selection: $landscape) {
              Label("竖屏", systemImage: "rectangle.portrait").tag(false)
              Label("横屏", systemImage: "rectangle").tag(true)
            }
            .pickerStyle(.segmented)
            HStack(spacing: 10) {
              Image(systemName: "plus.magnifyingglass").foregroundStyle(.tint).accessibilityHidden(true)
              Slider(value: $crop.zoom, in: 1...4)
                .accessibilityLabel("壁纸缩放")
                .accessibilityValue("\(crop.zoom.formatted(.number.precision(.fractionLength(1)))) 倍")
              Text("\(crop.zoom.formatted(.number.precision(.fractionLength(1))))×")
                .font(.caption.monospacedDigit()).accessibilityHidden(true)
              Button { crop = WallpaperCrop() } label: {
                Label("重置裁切", systemImage: "arrow.counterclockwise").labelStyle(.iconOnly)
                  .frame(minWidth: 44, minHeight: 44)
              }
              .disabled(crop == WallpaperCrop())
            }
            Text("拖动调整构图，双指缩放。导出尺寸为 \(Int(pixels.width)) × \(Int(pixels.height)) 像素。")
              .font(.footnote).foregroundStyle(.secondary)
            DisclosureGroup("微调位置") {
              VStack(alignment: .leading) {
                Text("水平方向").font(.footnote)
                Slider(value: $crop.horizontal).accessibilityLabel("水平位置")
                Text("垂直方向").font(.footnote)
                Slider(value: $crop.vertical).accessibilityLabel("垂直位置")
              }
            }
          } else if let loadError {
            ShaftStatus(title: "无法打开图片", icon: "photo", message: loadError) { retry += 1 }
          } else {
            ProgressView("准备图片…").frame(maxWidth: .infinity, minHeight: 260)
          }
        }
        .padding(20).frame(maxWidth: 620).frame(maxWidth: .infinity)
      }
      .background(ShaftTheme.background)
      .safeAreaInset(edge: .bottom, spacing: 0) {
        if let source = image?.cgImage {
          saveBar(source)
        }
      }
      .navigationTitle("制作壁纸").navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭", systemImage: "xmark") { dismiss() }.labelStyle(.iconOnly)
        }
        if pageCount > 1 {
          ToolbarItem(placement: .topBarTrailing) {
            Button("第 \(pageIndex + 1) 页", systemImage: "square.stack") { choosePage = true }
              .accessibilityLabel("选择壁纸页码")
              .accessibilityValue("第 \(pageIndex + 1) 页，共 \(pageCount) 页")
              .disabled(saving != nil)
          }
        }
      }
    }
    .task(id: LoadKey(page: pageIndex, retry: retry)) { await load() }
    .sheet(isPresented: $choosePage) {
      NavigationStack {
        List(0..<pageCount, id: \.self) { index in
          Button {
            pageIndex = index
            choosePage = false
          } label: {
            HStack {
              Text("第 \(index + 1) 页")
              Spacer()
              if index == pageIndex { Image(systemName: "checkmark") }
            }
          }
        }
        .navigationTitle("选择页码").navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("关闭", systemImage: "xmark") { choosePage = false }.labelStyle(.iconOnly)
          }
        }
      }
      .presentationDetents([.medium, .large])
    }
    .onDisappear { saving?.cancel() }
    .fileExporter(isPresented: $exporting, document: file, contentType: .jpeg,
                  defaultFilename: "pixiv-\(artworkID)-p\(pageIndex + 1)-wallpaper.jpg") { outcome in
      if case .failure(let error) = outcome { result = error.localizedDescription }
      file = nil
    }
    .alert("壁纸", isPresented: Binding(get: { result != nil }, set: { if !$0 { result = nil } })) {
      Button("好", role: .cancel) {}
    } message: { Text(result ?? "") }
  }

  private func saveBar(_ source: CGImage) -> some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 12))
    return VStack(spacing: 0) {
      Divider()
      layout {
        Button { save(source, toPhotos: true) } label: {
          if saving == nil {
            Label("保存到照片", systemImage: "square.and.arrow.down").frame(maxWidth: .infinity)
          } else {
            ProgressView("正在生成壁纸…").frame(maxWidth: .infinity)
          }
        }
        .buttonStyle(ShaftPrimaryButton())
        Button { save(source, toPhotos: false) } label: {
          HStack(spacing: 8) {
            Image(systemName: "square.and.arrow.up")
            Text(typeSize.isAccessibilitySize ? "导出 JPEG 文件" : "导出")
          }
            .padding(.horizontal, 10)
            .frame(minWidth: 48, minHeight: 48)
            .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 14))
        }
        .accessibilityLabel("导出 JPEG 文件")
        .accessibilityIdentifier("wallpaper.export")
      }
      .disabled(saving != nil)
      .padding(.horizontal, 20).padding(.vertical, 8)
      .frame(maxWidth: 620)
    }
    .frame(maxWidth: .infinity).background(ShaftTheme.surface)
  }

  private func preview(image: UIImage, size: CGSize, canvas: CGSize) -> some View {
    var view = crop
    view.zoom = min(4, max(1, view.zoom * pinch))
    let rect = view.dragging(drag, image: size, preview: canvas).rect(image: size, canvas: canvas)
    let scale = rect.width > 0 ? canvas.width / rect.width : 1
    return Image(uiImage: image).resizable()
      .frame(width: size.width * scale, height: size.height * scale)
      .offset(x: -rect.minX * scale, y: -rect.minY * scale)
      .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
      .clipped().contentShape(Rectangle())
      .gesture(DragGesture().updating($drag) { value, delta, _ in delta = value.translation }
        .onEnded { crop = crop.dragging($0.translation, image: size, preview: canvas) })
      .simultaneousGesture(MagnifyGesture().updating($pinch) { value, zoom, _ in zoom = value.magnification }
        .onEnded { crop.zoom = min(4, max(1, crop.zoom * $0.magnification)) })
      .accessibilityLabel("壁纸裁切预览")
  }

  private func load() async {
    loadError = nil
    image = nil
    crop = WallpaperCrop()
    do {
      let local = try? await downloads.files(for: artworkID)
      let cached: UIImage?
      if let local, local.indices.contains(pageIndex) {
        cached = try? await ArtworkImageCache.shared.localImage(at: local[pageIndex], size: 4800)
      } else {
        cached = nil
      }
      try Task.checkCancellation()
      if let cached { image = cached } else if let url {
        let loaded = try await ArtworkImageCache.shared.image(at: url, size: 4800, client: session.client, route: preferences.imageRoute)
        try Task.checkCancellation()
        image = loaded
      } else {
        throw ArtworkDownloadError.incomplete
      }
    } catch {
      if !Task.isCancelled { loadError = error.localizedDescription }
    }
  }

  private func save(_ source: CGImage, toPhotos: Bool) {
    guard saving == nil else { return }
    let size = pixels
    let rect = crop.rect(image: CGSize(width: source.width, height: source.height), canvas: size)
    saving = Task {
      defer { saving = nil }
      do {
        let jpeg = try await Task.detached(priority: .userInitiated) {
          guard let cropped = source.cropping(to: rect.integral),
                let bitmap = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                       bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                       bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
          else { throw PixivError.unexpectedResponse }
          bitmap.interpolationQuality = .high
          bitmap.draw(cropped, in: CGRect(origin: .zero, size: size))
          let data = NSMutableData()
          guard let output = bitmap.makeImage(),
                let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil)
          else { throw PixivError.unexpectedResponse }
          CGImageDestinationAddImage(destination, output, [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary)
          guard CGImageDestinationFinalize(destination) else { throw PixivError.unexpectedResponse }
          return data as Data
        }.value
        try Task.checkCancellation()
        if toPhotos {
          let url = FileManager.default.temporaryDirectory.appending(path: "wallpaper-\(UUID()).jpg")
          defer { try? FileManager.default.removeItem(at: url) }
          try jpeg.write(to: url, options: .atomic)
          try await PhotoLibraryExport.save([url])
          result = "已保存到「照片」。在系统设置的「墙纸」中选取这张图片即可使用。"
        } else {
          file = BinaryExportFile(data: jpeg)
          exporting = true
        }
      } catch {
        if !Task.isCancelled { result = error.localizedDescription }
      }
    }
  }
}
