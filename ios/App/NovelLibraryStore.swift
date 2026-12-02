import CoreFoundation
import CryptoKit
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
  var lastOpened: Date?
  var bookmarks: [Int] = []
}

enum LocalNovelEncoding: String, CaseIterable, Identifiable, Sendable {
  case automatic = "自动"
  case utf8 = "UTF-8"
  case utf16 = "UTF-16"
  case simplifiedChinese = "GB18030"
  case japanese = "Shift JIS"

  var id: Self { self }

  var foundation: String.Encoding? {
    switch self {
    case .automatic: nil
    case .utf8: .utf8
    case .utf16: .utf16
    case .simplifiedChinese:
      String.Encoding(
        rawValue: CFStringConvertEncodingToNSStringEncoding(
          CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)))
    case .japanese: .shiftJIS
    }
  }
}

struct LocalNovelImportResult {
  var imported = 0
  var duplicates = 0
  var failures: [String] = []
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
    let offline = NovelDocument(
      text: document.text, imageURLs: document.imageURLs, previousID: document.previousID,
      nextID: document.nextID)
    try write(offline, entry: entry)
  }

  func importText(from selection: [URL], encoding: LocalNovelEncoding) async
    -> LocalNovelImportResult
  {
    var result = LocalNovelImportResult()
    for selected in selection {
      if Task.isCancelled { break }
      let opened = selected.startAccessingSecurityScopedResource()
      defer { if opened { selected.stopAccessingSecurityScopedResource() } }
      do {
        let files = try await Task.detached(priority: .utility) { try Self.textFiles(at: selected) }
          .value
        for file in files {
          if Task.isCancelled { break }
          do {
            if try await importFile(file, encoding: encoding) {
              result.imported += 1
            } else {
              result.duplicates += 1
            }
          } catch is CancellationError {
            break
          } catch {
            result.failures.append("\(file.lastPathComponent) · \(error.localizedDescription)")
          }
        }
      } catch is CancellationError {
        break
      } catch {
        result.failures.append("\(selected.lastPathComponent) · \(error.localizedDescription)")
      }
    }
    return result
  }

  private func importFile(_ url: URL, encoding: LocalNovelEncoding) async throws -> Bool {
    let imported = try await Task.detached(priority: .userInitiated) {
      let values = try url.resourceValues(forKeys: [.fileSizeKey])
      let maxBytes = 16 * 1024 * 1024
      if let size = values.fileSize, size > maxBytes { throw NovelLibraryError.tooLarge }
      let data = try Data(contentsOf: url, options: [.mappedIfSafe])
      guard data.count <= maxBytes else { throw NovelLibraryError.tooLarge }
      let text = try Self.decodeText(data, encoding: encoding)
      let digest = SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
      return (text: text, digest: digest)
    }.value
    try Task.checkCancellation()
    let id = "local-" + imported.digest
    guard !entries.contains(where: { $0.id == id }) else { return false }
    let entry = NovelShelfEntry(
      id: id, pixivID: nil, title: url.deletingPathExtension().lastPathComponent,
      creator: "", date: .now)
    try write(NovelDocument(text: imported.text), entry: entry)
    return true
  }

  private nonisolated static func textFiles(at location: URL) throws -> [URL] {
    let properties: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .isRegularFileKey]
    let source = try location.resourceValues(forKeys: properties)
    guard source.isDirectory == true else {
      guard source.isSymbolicLink != true, source.isRegularFile == true else {
        throw NovelLibraryError.invalidText
      }
      return [location]
    }
    guard
      let iterator = FileManager.default.enumerator(
        at: location, includingPropertiesForKeys: Array(properties),
        options: [.skipsHiddenFiles, .skipsPackageDescendants])
    else { throw NovelLibraryError.invalidText }
    var texts: [URL] = []
    for case let file as URL in iterator {
      guard let values = try? file.resourceValues(forKeys: properties) else {
        iterator.skipDescendants()
        continue
      }
      if values.isSymbolicLink == true {
        iterator.skipDescendants()
      } else if values.isRegularFile == true && file.pathExtension.lowercased() == "txt" {
        texts.append(file)
      }
    }
    guard !texts.isEmpty else { throw NovelLibraryError.noTextFiles }
    return texts.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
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

  var recentBook: NovelShelfEntry? {
    entries.compactMap { book -> (NovelShelfEntry, Date)? in
      guard let date = readingStates[book.id]?.lastOpened else { return nil }
      return (book, date)
    }.max { $0.1 < $1.1 }?.0
  }

  func recordOpening(_ id: String) {
    guard entries.contains(where: { $0.id == id }) else { return }
    readingStates[id, default: NovelReadingState()].lastOpened = .now
    saveReadingStates()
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

  private nonisolated static func decodeText(_ data: Data, encoding: LocalNovelEncoding) throws
    -> String
  {
    let hasUTF16BOM = data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF])
    let encodings: [String.Encoding]
    if let specified = encoding.foundation {
      encodings = [specified]
    } else if hasUTF16BOM {
      encodings = [.utf16]
    } else {
      let chinese = LocalNovelEncoding.simplifiedChinese.foundation ?? .utf8
      let japaneseFirst = Locale.preferredLanguages.first?.hasPrefix("ja") == true
      encodings = japaneseFirst ? [.utf8, .shiftJIS, chinese] : [.utf8, chinese, .shiftJIS]
    }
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
  case noTextFiles

  var errorDescription: String? {
    switch self {
    case .tooLarge: "TXT 文件超过 16 MB。"
    case .invalidText: "无法读取 TXT 文件。请选择非空文本，或手动指定编码。"
    case .noTextFiles: "所选文件夹中没有 TXT 文件。"
    }
  }
}
