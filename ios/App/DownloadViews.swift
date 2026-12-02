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
            Button("发送到 aria2") { selectedOption = .aria2 }
            if store.downloads.contains(where: { $0.status == .complete }) {
              Button("批量导出") { selectedOption = .export }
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
        OfflineArtworkPreview(files: presentation.files)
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
    VStack(alignment: .leading, spacing: 6) {
      Text(item.title).font(.headline)
      if !item.creator.isEmpty {
        Text(item.creator).font(.subheadline).foregroundStyle(ShaftTheme.muted)
      }
      Text("\(statusText(item.status)) · \(item.completedPages)/\(item.pageCount) 页")
        .font(.footnote)
        .monospacedDigit()
        .foregroundStyle(ShaftTheme.muted)
      if item.status != .complete {
        ProgressView(value: Double(item.completedPages), total: Double(item.pageCount))
      }
      if let failure = item.failure {
        Text(failure).font(.footnote).foregroundStyle(ShaftTheme.muted)
      }
      actions(item)
    }
    .padding(.vertical, 6)
  }

  @ViewBuilder
  private func actions(_ item: ArtworkDownload) -> some View {
    switch item.status {
    case .queued, .downloading:
      Button("暂停") { run { try await store.pause(item.id) } }
        .buttonStyle(.borderless)
        .frame(minHeight: 44)
    case .paused, .failed:
      Button(item.status == .failed ? "重试" : "继续下载") { run { try await store.resume(item.id) } }
        .buttonStyle(.borderless)
        .frame(minHeight: 44)
    case .complete:
      HStack(spacing: 16) {
        Button("离线查看") { show(item.id, share: false) }
        Button("制作壁纸") { wallpaper = item }
          .accessibilityIdentifier("download.wallpaper.\(item.id)")
        Menu {
          Button("分享原图") { show(item.id, share: true) }
          Button(savingToPhotos.contains(item.id) ? "保存中…" : "存到照片") { savePhotos(item.id) }
            .disabled(savingToPhotos.contains(item.id))
        } label: {
          Label("导出", systemImage: "square.and.arrow.up")
        }
      }
      .buttonStyle(.borderless)
      .frame(minHeight: 44)
    }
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

  private func show(_ id: Int64, share: Bool) {
    run {
      presentation = Presentation(files: try await store.files(for: id), share: share)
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
        Button("全选已下载作品") { selected = Set(completed.map(\.id)) }
        ForEach(completed) { item in
          Toggle(
            item.title,
            isOn: Binding(
              get: { selected.contains(item.id) },
              set: { value in
                if value { selected.insert(item.id) } else { selected.remove(item.id) }
              }))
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
          Button("取消") { operation?.cancel() }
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
    Button("导出 ZIP（\(selected.count)）") { prepare() }
      .buttonStyle(ShaftPrimaryButton())
    Button("存到文件夹") { choosingFolder = true }.frame(minHeight: 48)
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
