import Photos
import PixShaftCore
import QuickLook
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct DownloadsView: View {
  @Environment(DownloadStore.self) private var store
  @State private var query = ""
  @State private var filter = DownloadFilter.all
  @State private var deleting: Removal?
  @State private var links: DownloadQueueResults?
  @State private var editingQueue = false
  @State private var presentation: Presentation?
  @State private var wallpaper: ArtworkDownload?
  @State private var error: String?
  @State private var selectedOption: Option?
  @State private var savingToPhotos: Set<Int64> = []
  @State private var savedToPhotos: String?

  private enum Option: Hashable {
    case export(Set<Int64>?)
    case aria2(Set<Int64>?)
  }

  private struct Presentation: Identifiable {
    let id = UUID()
    let files: [URL]
    let title: String
    let share: Bool
  }

  private struct Removal {
    let ids: Set<Int64>
    let filter: DownloadFilter
    let title: String
  }

  var body: some View {
    let results = DownloadQueueResults(downloads: store.downloads, query: query, filter: filter)
    let outstanding = results.items.filter { $0.status != .complete }
    let completed = results.items.filter { $0.status == .complete }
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
      if !store.downloads.isEmpty {
        queueControls(results)
        if results.items.isEmpty {
          ContentUnavailableView {
            Label("没有符合条件的下载", systemImage: "magnifyingglass")
          } actions: {
            Button("显示全部下载") { query = ""; filter = .all }
          }
        }
      }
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
    .searchable(text: $query, prompt: "搜索作品、画师或作品 ID")
    .scrollDismissesKeyboard(.interactively)
    .disabled(editingQueue)
    .toolbar {
      if !store.downloads.isEmpty {
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            if !results.items.isEmpty {
              Button("导出原图链接（\(results.items.count) 部作品）", systemImage: "link") {
                links = results
              }
              .accessibilityIdentifier("download.links")
              Button("发送到 aria2", systemImage: "paperplane") {
                selectedOption = .aria2(results.restrictedIDs)
              }
            }
            if !completed.isEmpty {
              Button("批量导出", systemImage: "shippingbox") {
                selectedOption = .export(results.restrictedIDs)
              }
            }
            Section {
              clearButton(.failed, items: outstanding.filter { $0.status == .failed })
              clearButton(.complete, items: completed)
            }
          } label: {
            Label("下载选项", systemImage: "ellipsis.circle")
          }
          .disabled(editingQueue || results.items.isEmpty)
          .accessibilityIdentifier("download.options")
        }
      }
    }
    .task { await store.start() }
    .navigationDestination(item: $selectedOption) { option in
      switch option {
      case .export(let ids): DownloadExportView(ids: ids)
      case .aria2(let ids): Aria2View(ids: ids)
      }
    }
    .sheet(item: $wallpaper) { item in
      WallpaperView(artworkID: item.id, pageIndex: 0, pageCount: item.pageCount)
    }
    .sheet(isPresented: Binding(get: { links != nil }, set: { if !$0 { links = nil } })) {
      if let links { DownloadLinksView(results: links) }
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
      deleting?.title ?? "删除下载？",
      isPresented: Binding(
        get: { deleting != nil }, set: { if !$0 { deleting = nil } }
      ), titleVisibility: .visible, presenting: deleting
    ) { item in
      Button("删除下载（\(item.ids.count)）", role: .destructive) {
        guard item.ids.isDisjoint(with: savingToPhotos) else { return }
        updateQueue { try await store.remove(item.ids, matching: item.filter) }
      }
      Button("取消", role: .cancel) {}
    } message: { item in
      Text("将删除这 \(item.ids.count) 项下载及其在应用内保存的原图和临时文件。已导出的副本会保留。")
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

  private func queueControls(_ results: DownloadQueueResults) -> some View {
    let actions = DownloadQueueAction.allCases.filter { !results.targets(for: $0).isEmpty }
    return HStack(spacing: 10) {
      Menu {
        Picker("下载状态", selection: $filter) {
          ForEach(DownloadFilter.allCases, id: \.self) { status in
            Text("\(status.title)（\(results.count(status))）").tag(status)
          }
        }
      } label: {
        Label("\(filter.title)（\(results.items.count)）", systemImage: "line.3.horizontal.decrease.circle")
          .frame(minHeight: 44)
      }
      .accessibilityIdentifier("download.filter")
      Spacer(minLength: 0)
      if actions.count > 1 {
        Menu {
          ForEach(actions, id: \.self) { action in queueButton(action, results: results) }
        } label: {
          Label("批量操作", systemImage: "checklist").frame(minHeight: 44)
        }
      } else if let action = actions.first {
        queueButton(action, results: results)
      }
    }
    .font(.subheadline.weight(.medium))
    .buttonStyle(.borderless)
    .listRowBackground(Color.clear)
    .listRowInsets(EdgeInsets())
  }

  private func queueButton(_ action: DownloadQueueAction, results: DownloadQueueResults) -> some View {
    let ids = results.targets(for: action)
    return Button("\(action.title) \(ids.count) 项", systemImage: action.icon) {
      updateQueue { try await store.apply(action, to: ids) }
    }
    .frame(minHeight: 44)
  }

  @ViewBuilder
  private func clearButton(_ scope: DownloadFilter, items: [ArtworkDownload]) -> some View {
    if !items.isEmpty {
      let ids = Set(items.map(\.id))
      let title = scope == .failed ? "清理失败任务" : "删除已完成下载"
      Button("\(title)（\(ids.count)）", systemImage: "trash", role: .destructive) {
        deleting = Removal(ids: ids, filter: scope, title: "\(title)？")
      }
      .disabled(!ids.isDisjoint(with: savingToPhotos))
    }
  }

  private func updateQueue(_ operation: @escaping () async throws -> Void) {
    guard !editingQueue else { return }
    editingQueue = true
    run {
      defer { editingQueue = false }
      try await operation()
      if store.downloads.isEmpty { query = ""; filter = .all }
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
                deleting = Removal(ids: [item.id], filter: .all, title: "删除「\(item.title)」？")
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

private extension DownloadFilter {
  var title: String {
    switch self {
    case .all: "全部"
    case .active: "进行中"
    case .paused: "已暂停"
    case .failed: "失败"
    case .complete: "已完成"
    }
  }
}

private extension DownloadQueueAction {
  var title: String {
    switch self {
    case .pause: "暂停"
    case .resume: "继续"
    case .retry: "重试"
    }
  }

  var icon: String {
    switch self {
    case .pause: "pause.fill"
    case .resume: "play.fill"
    case .retry: "arrow.clockwise"
    }
  }
}

private struct DownloadLinksView: View {
  @Environment(\.dismiss) private var dismiss
  let results: DownloadQueueResults
  @State private var exporting = false
  @State private var error: String?

  var body: some View {
    let links = results.originalLinks
    let pages = results.items.reduce(0) { $0 + $1.pageCount }
    NavigationStack {
      List {
        Section {
          Button("保存为 TXT", systemImage: "doc.badge.arrow.up") { exporting = true }
            .accessibilityIdentifier("download.links.save")
          ShareLink(item: links) { Label("分享链接", systemImage: "square.and.arrow.up") }
        } header: {
          Text("\(results.items.count) 部作品 · \(pages) 条原图链接")
        } footer: {
          Text("每页原图占一行，按下载列表中的作品和页码顺序排列。")
        }
        if let error { Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
      }
      .navigationTitle("导出原图链接")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭", systemImage: "xmark") { dismiss() }
            .labelStyle(.iconOnly).accessibilityIdentifier("download.links.close")
        }
      }
      .fileExporter(
        isPresented: $exporting, document: BinaryExportFile(data: Data(links.utf8)),
        contentType: .plainText, defaultFilename: "pixiv-links"
      ) { result in
        switch result {
        case .success: dismiss()
        case .failure(let failure): error = failure.localizedDescription
        }
      }
    }
    .presentationDetents([.medium, .large])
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
  let ids: Set<Int64>?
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
    store.downloads.filter { $0.status == .complete && (ids?.contains($0.id) ?? true) }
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
