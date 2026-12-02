import Photos
import PixShaftCore
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct DownloadsView: View {
  @Environment(DownloadStore.self) private var store
  @State private var deleting: ArtworkDownload?
  @State private var presentation: Presentation?
  @State private var wallpaper: ArtworkDownload?
  @State private var error: String?
  @State private var selectedOption: Option?
  @State private var savingToPhotos: Set<Int64> = []
  @State private var savedToPhotos: String?

  private enum Option: String, Identifiable {
    case export, aria2
    var id: Self { self }
  }

  private struct Presentation: Identifiable {
    let id = UUID()
    let files: [URL]
    let title: String
    let share: Bool
  }

  var body: some View {
    List {
      if let message = store.errorMessage {
        ShaftStatus(title: "无法读取下载队列", icon: "arrow.down.circle", message: message) {
          Task { await store.start() }
        }
      }
      if store.downloads.isEmpty && store.errorMessage == nil {
        ShaftStatus(
          title: "还没有下载", icon: "arrow.down.circle",
          message: "从作品详情或「稍后再看」将原图加入队列。")
      }
      let outstanding = store.downloads.filter { $0.status != .complete }
      let completed = store.downloads.filter { $0.status == .complete }
      if store.waitingForWiFi, outstanding.contains(where: { $0.status == .queued }) {
        Label("等待 Wi-Fi 后继续下载", systemImage: "wifi.slash")
          .font(.subheadline).foregroundStyle(.secondary)
      }
      downloadSection("下载队列", downloads: outstanding)
      downloadSection("已完成", downloads: completed)
    }
    .scrollContentBackground(.hidden)
    .background(ShaftTheme.background)
    .navigationTitle("下载")
    .toolbar {
      if !store.downloads.isEmpty {
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            Button("发送到 aria2", systemImage: "paperplane") { selectedOption = .aria2 }
            if store.downloads.contains(where: { $0.status == .complete }) {
              Button("批量导出", systemImage: "shippingbox") { selectedOption = .export }
            }
          } label: {
            Label("下载选项", systemImage: "ellipsis.circle")
          }
        }
      }
    }
    .task { await store.start() }
    .navigationDestination(item: $selectedOption) { option in
      switch option {
      case .export: DownloadExportView()
      case .aria2: Aria2View()
      }
    }
    .sheet(item: $wallpaper) { item in
      WallpaperView(artworkID: item.id, pageIndex: 0, pageCount: item.pageCount)
    }
    .sheet(item: $presentation) { presentation in
      if presentation.share {
        DownloadsShareSheet(files: presentation.files)
      } else {
        NavigationStack {
          OfflineArtworkPreview(files: presentation.files)
            .navigationTitle(presentation.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
              ToolbarItem(placement: .cancellationAction) {
                Button("关闭", systemImage: "xmark") { self.presentation = nil }
                  .labelStyle(.iconOnly).accessibilityIdentifier("download.preview.close")
              }
            }
        }
      }
    }
    .confirmationDialog(
      "删除这项下载？",
      isPresented: Binding(
        get: { deleting != nil }, set: { if !$0 { deleting = nil } }
      ), titleVisibility: .visible, presenting: deleting
    ) { item in
      Button("删除下载", role: .destructive) {
        deleting = nil
        run { try await store.remove(item.id) }
      }
    } message: { item in
      Text(item.title)
    }
    .alert(
      "已存到照片",
      isPresented: Binding(
        get: { savedToPhotos != nil }, set: { if !$0 { savedToPhotos = nil } })
    ) {
      Button("好", role: .cancel) {}
    } message: {
      Text(savedToPhotos ?? "")
    }
    .alert(
      "下载操作失败",
      isPresented: Binding(
        get: { error != nil }, set: { if !$0 { error = nil } }
      )
    ) {
      Button("好", role: .cancel) { error = nil }
    } message: {
      Text(error ?? "")
    }
  }

  @ViewBuilder
  private func downloadSection(_ title: String, downloads: [ArtworkDownload]) -> some View {
    if !downloads.isEmpty {
      Section(title) {
        ForEach(downloads) { item in
          downloadRow(item)
            .swipeActions(allowsFullSwipe: false) {
              Button(role: .destructive) {
                deleting = item
              } label: {
                Label("删除", systemImage: "trash")
              }
              .disabled(savingToPhotos.contains(item.id))
            }
        }
      }
    }
  }

  private func downloadRow(_ item: ArtworkDownload) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      if item.status == .complete {
        Button {
          show(item, share: false)
        } label: {
          HStack(spacing: 12) {
            OfflineDownloadCover(id: item.id)
            downloadTitle(item)
            Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(ShaftTheme.muted)
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("离线查看，\(item.title)")
        .accessibilityValue([item.creator, "\(item.pageCount) 页"].filter { !$0.isEmpty }.joined(separator: "，"))
        .accessibilityIdentifier("download.preview.\(item.id)")
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 8) { completedActions(item) }.fixedSize(horizontal: true, vertical: false)
          VStack(alignment: .leading, spacing: 4) { completedActions(item) }
        }
        .controlSize(.large)
      } else {
        HStack(alignment: .center, spacing: 12) {
          downloadTitle(item)
          let paused = item.status == .paused
          let failed = item.status == .failed
          Button {
            run {
              if paused || failed { try await store.resume(item.id) }
              else { try await store.pause(item.id) }
            }
          } label: {
            Label(failed ? "重试" : paused ? "继续下载" : "暂停",
                  systemImage: failed ? "arrow.clockwise" : paused ? "play.fill" : "pause.fill")
              .labelStyle(.iconOnly)
              .frame(width: 44, height: 44)
              .background(.tint.opacity(0.12), in: Circle())
          }
          .buttonStyle(.borderless)
          .accessibilityIdentifier("download.transfer.\(item.id)")
        }
        ProgressView(value: Double(item.completedPages), total: Double(max(1, item.pageCount)))
          .accessibilityHidden(true)
        if let failure = item.failure {
          Label(failure, systemImage: "exclamationmark.triangle")
            .font(.footnote).foregroundStyle(ShaftTheme.muted)
        }
      }
    }
    .padding(.vertical, 5)
  }

  private func downloadTitle(_ item: ArtworkDownload) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      Text(item.title).font(.headline).foregroundStyle(.primary)
      if !item.creator.isEmpty { Text(item.creator).font(.subheadline).foregroundStyle(ShaftTheme.muted) }
      Text(item.status == .complete ? "\(item.pageCount) 页" : "\(statusText(item.status)) · \(item.completedPages)/\(item.pageCount) 页")
        .font(.footnote.monospacedDigit()).foregroundStyle(ShaftTheme.muted)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder private func completedActions(_ item: ArtworkDownload) -> some View {
    Button("制作壁纸", systemImage: "iphone") { wallpaper = item }
      .buttonStyle(.bordered)
      .accessibilityIdentifier("download.wallpaper.\(item.id)")
    Button(savingToPhotos.contains(item.id) ? "保存中…" : "存到照片", systemImage: "photo.badge.plus") { savePhotos(item.id) }
      .buttonStyle(.bordered)
      .disabled(savingToPhotos.contains(item.id))
      .accessibilityIdentifier("download.photos.\(item.id)")
    Button {
      show(item, share: true)
    } label: {
      Label("分享原图", systemImage: "square.and.arrow.up")
        .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
    }
    .buttonStyle(.borderless)
    .accessibilityIdentifier("download.share.\(item.id)")
  }

  private func statusText(_ status: ArtworkDownload.Status) -> String {
    switch status {
    case .queued: "等待"
    case .downloading: "下载中"
    case .paused: "已暂停"
    case .failed: "失败"
    case .complete: "已完成"
    }
  }

  private func show(_ item: ArtworkDownload, share: Bool) {
    run {
      presentation = Presentation(files: try await store.files(for: item.id), title: item.title, share: share)
    }
  }

  private func savePhotos(_ id: Int64) {
    guard savingToPhotos.insert(id).inserted else { return }
    run {
      defer { savingToPhotos.remove(id) }
      let files = try await store.files(for: id)
      try await PhotoLibraryExport.save(files)
      savedToPhotos = "已保存 \(files.count) 张图片。"
    }
  }

  private func run(_ operation: @escaping () async throws -> Void) {
    Task {
      do { try await operation() } catch { self.error = error.localizedDescription }
    }
  }
}

private struct OfflineDownloadCover: View {
  @Environment(DownloadStore.self) private var store
  let id: Int64
  @State private var image: UIImage?

  var body: some View {
    RoundedRectangle(cornerRadius: 10)
      .fill(ShaftTheme.placeholder)
      .frame(width: 62, height: 72)
      .overlay {
        if let image {
          Image(uiImage: image).resizable().scaledToFill()
        } else {
          Image(systemName: "photo").foregroundStyle(ShaftTheme.muted)
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 10))
      .accessibilityHidden(true)
      .task(id: id) {
        image = nil
        guard let file = try? await store.files(for: id).first,
          let cover = try? await ArtworkImageCache.shared.localImage(at: file, size: 216), !Task.isCancelled
        else { return }
        image = cover
      }
  }
}

private struct DownloadExportView: View {
  @Environment(DownloadStore.self) private var store
  @State private var selected: Set<Int64> = []
  @AppStorage("downloadFilenameTemplate.v1") private var template = "{id}-p{page}"
  @AppStorage("downloadCaptionExport.v1") private var captions = false
  @State private var operation: Task<Void, Never>?
  @State private var archive: URL?
  @State private var sharing = false
  @State private var choosingFolder = false
  @State private var exportedFolder: String?
  @State private var error: String?

  private var completed: [ArtworkDownload] {
    store.downloads.filter { $0.status == .complete }
  }

  var body: some View {
    Form {
      Section {
        TextField("文件命名模板", text: $template)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
        Toggle("包含作品说明 TXT", isOn: $captions)
      } header: {
        Text("导出选项")
      } footer: {
        Text("可用字段为 {id}、{title}、{artist}、{page}。图片扩展名会自动保留。")
      }
      Section("选择作品") {
        let allIDs = Set(completed.map(\.id))
        let allSelected = !allIDs.isEmpty && allIDs.isSubset(of: selected)
        Button(allSelected ? "取消全选" : "全选已下载作品", systemImage: allSelected ? "square" : "checkmark.square") {
          selected = allSelected ? [] : allIDs
        }
        .disabled(allIDs.isEmpty)
        ForEach(completed) { item in
          let checked = selected.contains(item.id)
          Button {
            if checked { selected.remove(item.id) } else { selected.insert(item.id) }
          } label: {
            HStack(spacing: 12) {
              Image(systemName: checked ? "checkmark.circle.fill" : "circle")
                .font(.title3).foregroundStyle(.tint).accessibilityHidden(true)
              Text(item.title).foregroundStyle(.primary)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityAddTraits(checked ? [.isSelected] : [])
        }
      }
      if let error {
        Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
      }
      if let exportedFolder {
        Label("已保存到 \(exportedFolder)", systemImage: "checkmark.circle")
      }
    }
    .disabled(operation != nil)
    .navigationTitle("批量导出")
    .safeAreaInset(edge: .bottom) {
      if operation != nil {
        HStack {
          ProgressView("正在导出…")
          Button("取消", systemImage: "xmark.circle") { operation?.cancel() }
        }
        .padding()
        .frame(maxWidth: .infinity)
        .background(.regularMaterial)
      } else {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 16) { exportButtons }
          VStack(spacing: 8) { exportButtons }
        }
        .disabled(selected.isEmpty)
        .padding(12)
      }
    }
    .fileImporter(isPresented: $choosingFolder, allowedContentTypes: [.folder]) { result in
      switch result {
      case .success(let directory): save(to: directory)
      case .failure(let failure): error = failure.localizedDescription
      }
    }
    .sheet(isPresented: $sharing, onDismiss: clearArchive) {
      if let archive { DownloadsShareSheet(files: [archive]) }
    }
    .onDisappear {
      operation?.cancel()
      if !sharing { clearArchive() }
    }
  }

  @ViewBuilder private var exportButtons: some View {
    Button("导出 ZIP（\(selected.count)）", systemImage: "shippingbox") { prepare() }
      .buttonStyle(ShaftPrimaryButton())
    Button("存到文件夹", systemImage: "folder") { choosingFolder = true }.frame(minHeight: 48)
  }

  private func prepare() {
    guard operation == nil, !selected.isEmpty else { return }
    let ids = selected
    let naming = template
    let includeCaptions = captions
    error = nil
    exportedFolder = nil
    operation = Task {
      defer { operation = nil }
      do {
        archive = try await store.exportArchive(
          ids: ids, template: naming, captions: includeCaptions)
        sharing = true
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }

  private func save(to directory: URL) {
    guard operation == nil, !selected.isEmpty else { return }
    let ids = selected
    let naming = template
    let includeCaptions = captions
    error = nil
    exportedFolder = nil
    operation = Task {
      defer { operation = nil }
      do {
        let output = try await store.exportFolder(
          ids: ids, template: naming, captions: includeCaptions, inside: directory)
        exportedFolder = output.lastPathComponent
      } catch {
        if !Task.isCancelled { self.error = error.localizedDescription }
      }
    }
  }

  private func clearArchive() {
    if let archive {
      try? FileManager.default.removeItem(at: archive.deletingLastPathComponent())
      self.archive = nil
    }
  }
}

private struct DownloadsShareSheet: UIViewControllerRepresentable {
  let files: [URL]

  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: files, applicationActivities: nil)
  }

  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private struct OfflineArtworkPreview: UIViewControllerRepresentable {
  let files: [URL]

  func makeCoordinator() -> Coordinator { Coordinator(files: files) }

  func makeUIViewController(context: Context) -> QLPreviewController {
    let preview = QLPreviewController()
    preview.dataSource = context.coordinator
    return preview
  }

  func updateUIViewController(_ controller: QLPreviewController, context: Context) {}

  final class Coordinator: NSObject, QLPreviewControllerDataSource {
    let files: [URL]
    init(files: [URL]) { self.files = files }

    func numberOfPreviewItems(in controller: QLPreviewController) -> Int { files.count }

    func previewController(_ controller: QLPreviewController, previewItemAt index: Int)
      -> any QLPreviewItem
    {
      files[index] as NSURL
    }
  }
}

enum PhotoLibraryExport {
  static func save(_ files: [URL], resourceType: PHAssetResourceType = .photo) async throws {
    guard !files.isEmpty else { return }
    let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
    guard status == .authorized || status == .limited else { throw SaveError.permission }
    try Task.checkCancellation()
    try await PHPhotoLibrary.shared().performChanges {
      for file in files {
        let request = PHAssetCreationRequest.forAsset()
        request.addResource(with: resourceType, fileURL: file, options: nil)
      }
    }
  }

  private enum SaveError: LocalizedError {
    case permission

    var errorDescription: String? { "请在系统设置中允许 PixShaft 向「照片」添加内容。" }
  }
}
