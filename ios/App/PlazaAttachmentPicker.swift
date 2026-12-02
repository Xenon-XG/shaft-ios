import Foundation
import ImageIO
import Observation
import PhotosUI
import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class PlazaAttachmentDraft {
  struct Item: Identifiable, Sendable {
    let id: UUID
    let name: String
    let upload: ShaftPlazaUpload
    var ticket: ShaftPlazaUploadTicket?
    var media: ShaftPlazaMedia?
  }

  private let folder = FileManager.default.temporaryDirectory.appending(path: "shaft-media-\(UUID().uuidString)")
  private(set) var items: [Item] = []
  private(set) var processing = false
  private(set) var uploadIndex: Int?
  private(set) var issue: String?
  private let limit: Int

  init(limit: Int) { self.limit = limit }

  deinit { try? FileManager.default.removeItem(at: folder) }

  var remaining: Int { limit - items.count }
  var title: String { "图片（\(items.count)/\(limit)）" }

  func addPhotos(_ photos: [PhotosPickerItem]) async {
    guard !processing else { return }
    processing = true
    issue = nil
    defer { processing = false }
    for photo in photos.prefix(remaining) {
      do {
        try Task.checkCancellation()
        guard let data = try await photo.loadTransferable(type: Data.self) else { throw ImportFailure.unreadable }
        try append(data, name: "照片")
      } catch {
        if Task.isCancelled { return }
        issue = error.localizedDescription
      }
    }
  }

  func addFiles(_ result: Result<[URL], Error>) async {
    guard !processing else { return }
    processing = true
    issue = nil
    defer { processing = false }
    do {
      for file in try result.get().prefix(remaining) {
        do {
          let data = try await Task.detached(priority: .utility) {
            let granted = file.startAccessingSecurityScopedResource()
            defer { if granted { file.stopAccessingSecurityScopedResource() } }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            var data = Data()
            while data.count <= ShaftPlazaUpload.maxBytes {
              let count = min(256 * 1_024, ShaftPlazaUpload.maxBytes + 1 - data.count)
              guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else { break }
              data.append(chunk)
            }
            return data
          }.value
          try append(data, name: file.lastPathComponent)
        } catch {
          if Task.isCancelled { return }
          issue = error.localizedDescription
        }
      }
    } catch {
      if !Task.isCancelled { issue = error.localizedDescription }
    }
  }

  func remove(_ id: UUID) {
    guard let index = items.firstIndex(where: { $0.id == id }) else { return }
    let removed = items.remove(at: index)
    try? FileManager.default.removeItem(at: removed.upload.file)
  }

  func upload(
    using client: ShaftPlaza, isCurrent: @escaping @MainActor @Sendable () -> Bool
  ) async throws -> [ShaftPlazaMedia] {
    let snapshot = items
    var completed: [ShaftPlazaMedia] = []
    defer { uploadIndex = nil }
    for (index, item) in snapshot.enumerated() {
      try Task.checkCancellation()
      guard isCurrent() else { throw CancellationError() }
      if let media = item.media {
        completed.append(media)
        continue
      }
      uploadIndex = index + 1
      let media = try await client.upload(item.upload, resuming: item.ticket) { ticket in
        try await self.remember(ticket, for: item.id, isCurrent: isCurrent)
      }
      guard isCurrent(), let index = items.firstIndex(where: { $0.id == item.id })
      else { throw CancellationError() }
      items[index].media = media
      items[index].ticket = nil
      completed.append(media)
    }
    return completed
  }

  private func remember(
    _ ticket: ShaftPlazaUploadTicket, for id: UUID, isCurrent: @MainActor () -> Bool
  ) throws {
    try Task.checkCancellation()
    guard isCurrent(), let index = items.firstIndex(where: { $0.id == id }) else { throw CancellationError() }
    items[index].ticket = ticket
  }

  private func append(_ data: Data, name: String) throws {
    try Task.checkCancellation()
    guard remaining > 0 else { return }
    guard data.count <= ShaftPlazaUpload.maxBytes else { throw ImportFailure.tooLarge }
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let identifier = CGImageSourceGetType(source), let type = UTType(identifier as String),
      let mime = type.preferredMIMEType, ShaftPlazaUpload.contentTypes.contains(mime)
    else { throw ImportFailure.unsupported }
    guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int,
      let height = properties[kCGImagePropertyPixelHeight] as? Int
    else { throw ImportFailure.unreadable }
    let id = UUID()
    let file = folder.appending(path: id.uuidString)
    guard let upload = ShaftPlazaUpload(
      file: file, contentType: mime, size: data.count, width: width, height: height)
    else { throw ImportFailure.unreadable }
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try data.write(to: file, options: [.atomic, .completeFileProtection])
    items.append(Item(id: id, name: name, upload: upload))
  }

  private enum ImportFailure: LocalizedError {
    case unsupported, unreadable, tooLarge

    var errorDescription: String? {
      switch self {
      case .unsupported: "请选择 JPEG、PNG、WebP 或 GIF 图片。"
      case .unreadable: "无法读取所选图片。"
      case .tooLarge: "每张图片最多 30 MB。"
      }
    }
  }
}

struct PlazaAttachmentPicker: View {
  let draft: PlazaAttachmentDraft
  @State private var selected = [PhotosPickerItem]()
  @State private var importing = false
  @State private var importTask: Task<Void, Never>?

  var body: some View {
    Section {
      ForEach(Array(draft.items.enumerated()), id: \.element.id) { index, item in
        HStack {
          Label { Text(verbatim: "\(index + 1). \(item.name)") } icon: { Image(systemName: "photo") }
            .lineLimit(1)
          Spacer()
          Button(role: .destructive) { draft.remove(item.id) } label: {
            Label("移除图片 \(index + 1)", systemImage: "xmark.circle").labelStyle(.iconOnly)
          }
          .buttonStyle(.borderless)
          .disabled(draft.processing)
        }
      }
      if draft.remaining > 0 {
        PhotosPicker(
          selection: $selected, maxSelectionCount: max(draft.remaining, 1),
          matching: .images, preferredItemEncoding: .compatible
        ) {
          Label("从相册选择", systemImage: "photo.on.rectangle")
        }
        .disabled(draft.processing)
        Button("从文件选择", systemImage: "folder") { importing = true }.disabled(draft.processing)
      }
      if draft.processing { ProgressView("正在读取图片…") }
      if let index = draft.uploadIndex { ProgressView("正在上传第 \(index)/\(draft.items.count) 张图片…") }
      if let issue = draft.issue { Text(issue).font(.footnote).foregroundStyle(.secondary) }
    } header: {
      Text(draft.title)
    }
    .onChange(of: selected) { _, photos in
      guard !photos.isEmpty else { return }
      selected = []
      importTask = Task { await draft.addPhotos(photos) }
    }
    .fileImporter(
      isPresented: $importing, allowedContentTypes: [.jpeg, .png, .webP, .gif], allowsMultipleSelection: true
    ) { result in
      importTask = Task { await draft.addFiles(result) }
    }
    .onDisappear { importTask?.cancel() }
  }
}
