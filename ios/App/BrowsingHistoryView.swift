import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class HistoryStore {
  private let history = BrowsingHistory(
    file: URL.applicationSupportDirectory.appending(path: "PixShaft/History.json"))
  private(set) var entries: [HistoryEntry] = []
  private(set) var error: String?

  func reload() async {
    await update { try await history.entries() }
  }

  func visit(_ entry: HistoryEntry) async {
    guard UserDefaults.standard.object(forKey: "recordBrowsingHistory.v1") as? Bool ?? true
    else { return }
    await update { try await history.record(entry) }
  }

  func remove(_ id: String) async {
    await update { try await history.remove(id: id) }
  }

  func clear() async {
    await update { try await history.clear() }
  }

  func export() async throws -> Data { try await history.export() }

  func snapshot() async throws -> [HistoryEntry] { try await history.entries() }

  func merge(_ records: [HistoryEntry]) async throws {
    entries = try await history.merge(records)
    error = nil
  }

  func restore(_ url: URL) async {
    await update {
      let bytes = try await Task.detached(priority: .utility) {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try Data(contentsOf: url, options: .mappedIfSafe)
      }.value
      return try await history.restore(bytes)
    }
  }

  private func update(_ operation: () async throws -> [HistoryEntry]) async {
    do {
      entries = try await operation()
      error = nil
    } catch {
      self.error = error.localizedDescription
    }
  }
}

struct BrowsingHistoryView: View {
  @Environment(HistoryStore.self) private var store
  @State private var kind = HistoryEntry.Kind.artwork
  @State private var importing = false
  @State private var exporting = false
  @State private var confirmingClear = false
  @State private var exportFile: BinaryExportFile?
  @State private var failure: String?

  var body: some View {
    List {
      Section {
        Picker("浏览记录类别", selection: $kind) {
          Text("插画与漫画").tag(HistoryEntry.Kind.artwork)
          Text("小说").tag(HistoryEntry.Kind.novel)
          Text("画师").tag(HistoryEntry.Kind.artist)
        }
        .pickerStyle(.segmented)
      }
      let results = store.entries.filter { $0.kind == kind }
      if results.isEmpty {
        ContentUnavailableView("还没有浏览记录", systemImage: "clock.arrow.circlepath")
      }
      ForEach(results) { item in
        NavigationLink(value: item.link) {
          HStack(spacing: 12) {
            if let cover = item.thumbnail {
              PixivImage(url: cover, maxPixels: 132, label: "", contentMode: .fill)
                .frame(width: 46, height: 46)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 5) {
              Text(item.title).font(.subheadline)
              Text(item.date.formatted(date: .abbreviated, time: .shortened))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
          }
          .frame(minHeight: 48)
        }
        .swipeActions(allowsFullSwipe: false) {
          Button("删除", role: .destructive) { Task { await store.remove(item.id) } }
        }
      }
      if let message = store.error ?? failure {
        Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
      }
    }
    .navigationTitle("浏览记录")
    .task { await store.reload() }
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button("导入 JSON 备份") { importing = true }
          Button("导出 JSON 备份") { prepareExport() }.disabled(store.entries.isEmpty)
          Button("清空浏览记录", role: .destructive) { confirmingClear = true }
            .disabled(store.entries.isEmpty)
        } label: {
          Label("浏览记录选项", systemImage: "ellipsis.circle")
        }
      }
    }
    .confirmationDialog("清空本机浏览记录？", isPresented: $confirmingClear, titleVisibility: .visible) {
      Button("清空", role: .destructive) { Task { await store.clear() } }
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
      switch result {
      case .success(let url):
        failure = nil
        Task { await store.restore(url) }
      case .failure(let error): failure = error.localizedDescription
      }
    }
    .fileExporter(
      isPresented: $exporting, document: exportFile, contentType: .json,
      defaultFilename: "PixShaft-History"
    ) { result in
      if case .failure(let error) = result { failure = error.localizedDescription }
      exportFile = nil
    }
  }

  private func prepareExport() {
    Task {
      do {
        failure = nil
        exportFile = BinaryExportFile(data: try await store.export())
        exporting = true
      } catch {
        failure = error.localizedDescription
      }
    }
  }
}
