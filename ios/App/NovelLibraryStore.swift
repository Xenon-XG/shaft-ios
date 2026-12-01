import Foundation
import Observation
import PixShaftCore

struct NovelShelfEntry: Codable, Identifiable, Hashable {
  let id: String
  let pixivID: Int64?
  let title: String
  let creator: String
  let date: Date

  var usesPixivMarkup: Bool { pixivID != nil }

  static func key(pixivID: Int64) -> String { "pixiv-\(pixivID)" }
}

struct NovelReadingState: Codable {
  var position: Int?
  var bookmarks: [Int] = []
}

@MainActor
@Observable
final class NovelLibraryStore {
  private(set) var entries: [NovelShelfEntry] = []
  private(set) var loadError: String?
  private var readingStates: [String: NovelReadingState] = [:]
  private static let progressKey = "novelProgress.v1"
  private let root: URL

  init() {
    root = URL.applicationSupportDirectory.appending(
      path: "PixShaft/Novels", directoryHint: .isDirectory)
    reload()
    if let data = UserDefaults.standard.data(forKey: Self.progressKey) {
      readingStates =
        (try? JSONDecoder().decode([String: NovelReadingState].self, from: data)) ?? [:]
    }
  }

  func reload() {
    do {
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      let children = try FileManager.default.contentsOfDirectory(
        at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
      let decoder = JSONDecoder()
      entries = children.compactMap { directory in
        guard let data = try? Data(contentsOf: directory.appending(path: "book.json")),
          let book = try? decoder.decode(NovelShelfEntry.self, from: data),
          directory.lastPathComponent == book.id,
          FileManager.default.fileExists(atPath: directory.appending(path: "document.json").path)
        else { return nil }
        return book
      }.sorted { $0.date > $1.date }
      loadError = nil
    } catch {
      loadError = error.localizedDescription
    }
  }

  func entry(forPixivID id: Int64) -> NovelShelfEntry? {
    entries.first { $0.pixivID == id }
  }

  func save(_ document: NovelDocument, for novel: Novel) throws {
    let entry = NovelShelfEntry(
      id: NovelShelfEntry.key(pixivID: novel.id), pixivID: novel.id,
      title: novel.title, creator: novel.creator, date: Date())
    try write(document, entry: entry)
  }

  func importText(from url: URL) async throws {
    let imported = try await Task.detached(priority: .userInitiated) {
      let opened = url.startAccessingSecurityScopedResource()
      defer { if opened { url.stopAccessingSecurityScopedResource() } }
      let values = try url.resourceValues(forKeys: [.fileSizeKey])
      if let size = values.fileSize, size > 16 * 1024 * 1024 { throw NovelLibraryError.tooLarge }
      let data = try Data(contentsOf: url, options: [.mappedIfSafe])
      guard data.count <= 16 * 1024 * 1024 else { throw NovelLibraryError.tooLarge }
      return try Self.decodeText(data)
    }.value
    try Task.checkCancellation()
    let entry = NovelShelfEntry(
      id: "local-\(UUID().uuidString)", pixivID: nil,
      title: url.deletingPathExtension().lastPathComponent,
      creator: "", date: Date())
    try write(NovelDocument(text: imported), entry: entry)
  }

  func document(for entry: NovelShelfEntry) async throws -> NovelDocument {
    let url = folder(for: entry).appending(path: "document.json")
    return try await Task.detached(priority: .userInitiated) {
      try JSONDecoder().decode(NovelDocument.self, from: Data(contentsOf: url))
    }.value
  }

  func remove(_ book: NovelShelfEntry) throws {
    try FileManager.default.removeItem(at: folder(for: book))
    entries.removeAll { $0.id == book.id }
    if book.pixivID == nil {
      readingStates.removeValue(forKey: book.id)
      saveReadingStates()
    }
  }

  func readingState(for id: String) -> NovelReadingState {
    readingStates[id] ?? NovelReadingState()
  }

  func savePosition(_ position: Int, for id: String) {
    guard readingStates[id]?.position != position else { return }
    readingStates[id, default: NovelReadingState()].position = position
    saveReadingStates()
  }

  func toggleBookmark(at position: Int, for id: String) {
    var state = readingState(for: id)
    if let index = state.bookmarks.firstIndex(of: position) {
      state.bookmarks.remove(at: index)
    } else {
      state.bookmarks.append(position)
      state.bookmarks.sort()
    }
    readingStates[id] = state
    saveReadingStates()
  }

  private func saveReadingStates() {
    if let encoded = try? JSONEncoder().encode(readingStates) {
      UserDefaults.standard.set(encoded, forKey: Self.progressKey)
    }
  }

  private func write(_ document: NovelDocument, entry: NovelShelfEntry) throws {
    let folder = folder(for: entry)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let encoder = JSONEncoder()
    try encoder.encode(document).write(
      to: folder.appending(path: "document.json"), options: .atomic)
    try encoder.encode(entry).write(to: folder.appending(path: "book.json"), options: .atomic)
    entries.removeAll { $0.id == entry.id }
    entries.insert(entry, at: 0)
  }

  private func folder(for entry: NovelShelfEntry) -> URL {
    root.appending(path: entry.id, directoryHint: .isDirectory)
  }

  private nonisolated static func decodeText(_ data: Data) throws -> String {
    let hasUTF16BOM = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
    let encodings: [String.Encoding] = hasUTF16BOM ? [.utf16] : [.utf8, .shiftJIS]
    for encoding in encodings {
      if let text = String(data: data, encoding: encoding),
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      {
        return text
      }
    }
    throw NovelLibraryError.invalidText
  }
}

private enum NovelLibraryError: LocalizedError {
  case tooLarge
  case invalidText

  var errorDescription: String? {
    switch self {
    case .tooLarge: "TXT 文件超过 16 MB。"
    case .invalidText: "无法读取 TXT 文件。请选择非空的 UTF-8、UTF-16 或 Shift JIS 文本。"
    }
  }
}
