import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class HistoryStore {
  let cloud = CloudHistoryStore()
  private let history = BrowsingHistory(
    file: URL.applicationSupportDirectory.appending(path: "PixShaft/History.json"))
  private(set) var entries: [HistoryEntry] = []
  private(set) var error: String?

  func reload() async {
    await update { try await history.entries() }
  }

  func visit(_ entry: HistoryEntry, accountID: Int64?) async {
    guard UserDefaults.standard.object(forKey: "recordBrowsingHistory.v1") as? Bool ?? true
    else { return }
    let scope = cloud.revision
    if await update({ try await history.record(entry) }), let accountID {
      await cloud.enqueue(entry, owner: accountID, scope: scope)
    }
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

  @discardableResult
  private func update(_ operation: () async throws -> [HistoryEntry]) async -> Bool {
    do {
      entries = try await operation()
      error = nil
      return true
    } catch {
      self.error = error.localizedDescription
      return false
    }
  }
}

struct BrowsingHistoryView: View {
  @Environment(HistoryStore.self) private var store
  @Environment(\.calendar) private var calendar
  @Environment(\.dynamicTypeSize) private var typeSize
  @AppStorage("recordBrowsingHistory.v1") private var recordsHistory = true
  @State private var kind: HistoryEntry.Kind?
  @State private var query = ""
  @State private var importing = false
  @State private var exporting = false
  @State private var confirmingClear = false
  @State private var exportFile: BinaryExportFile?
  @State private var failure: String?

  var body: some View {
    let search = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let matches = store.entries.filter { entry in
      (kind == nil || kind == entry.kind) && (search.isEmpty
        || entry.title.localizedStandardContains(search) || String(entry.targetID).contains(search))
    }
    let days = Dictionary(grouping: matches) { calendar.startOfDay(for: $0.date) }
    List {
      Section {
        if typeSize.isAccessibilitySize {
          categories.pickerStyle(.menu)
        } else {
          categories.pickerStyle(.segmented)
        }
      }
      if matches.isEmpty, store.error == nil {
        if !search.isEmpty {
          ContentUnavailableView.search(text: search)
        } else if store.entries.isEmpty && !recordsHistory {
          ContentUnavailableView {
            Label("浏览记录已暂停", systemImage: "pause.circle")
          } actions: {
            Button("开启记录", systemImage: "play.fill") { recordsHistory = true }
          }
        } else {
          ContentUnavailableView(kind == nil ? "还没有浏览记录" : "这个类别还没有浏览记录",
                                 systemImage: "clock.arrow.circlepath")
        }
      }
      ForEach(days.keys.sorted(by: >), id: \.self) { day in
        Section(dayTitle(day)) {
          ForEach(days[day] ?? []) { item in
            NavigationLink { PixivLinkScreen(link: item.link) } label: {
              HistoryEntryRow(entry: item, showsDay: false)
            }
            .swipeActions(allowsFullSwipe: false) {
              Button("删除", systemImage: "trash", role: .destructive) { Task { await store.remove(item.id) } }
            }
          }
        }
      }
      if let message = store.error ?? failure {
        Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary)
      }
    }
    .navigationTitle("浏览记录")
    .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "搜索标题、画师名或 ID")
    .scrollDismissesKeyboard(.interactively)
    .task { await store.reload() }
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        NavigationLink {
          ShaftCloudHistoryView()
        } label: {
          Label("云端浏览记录", systemImage: "cloud")
        }
      }
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button("导入 JSON 备份", systemImage: "square.and.arrow.down") { importing = true }
          Button("导出 JSON 备份", systemImage: "square.and.arrow.up") { prepareExport() }.disabled(store.entries.isEmpty)
          Button("清空浏览记录", systemImage: "trash", role: .destructive) { confirmingClear = true }
            .disabled(store.entries.isEmpty)
        } label: {
          Label("浏览记录选项", systemImage: "ellipsis.circle")
        }
      }
    }
    .confirmationDialog("清空本机浏览记录？", isPresented: $confirmingClear, titleVisibility: .visible) {
      Button("清空", role: .destructive) { Task { await store.clear() } }
    } message: {
      Text("将删除全部类别的 \(store.entries.count) 条本机记录。")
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

  private var categories: some View {
    Picker("浏览记录类别", selection: $kind) {
      Text("全部").tag(nil as HistoryEntry.Kind?)
      Text("插画与漫画").tag(HistoryEntry.Kind?.some(.artwork))
      Text("小说").tag(HistoryEntry.Kind?.some(.novel))
      Text("画师").tag(HistoryEntry.Kind?.some(.artist))
    }
  }

  private func dayTitle(_ day: Date) -> String {
    if calendar.isDateInToday(day) { return "今天" }
    if calendar.isDateInYesterday(day) { return "昨天" }
    return day.formatted(date: .abbreviated, time: .omitted)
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

struct HistoryEntryRow: View {
  let entry: HistoryEntry
  var showsDay = true

  var body: some View {
    HStack(spacing: 12) {
      if let cover = entry.thumbnail {
        PixivImage(url: cover, maxPixels: 132, label: "", contentMode: .fill)
          .frame(width: 46, height: 46)
          .clipShape(RoundedRectangle(cornerRadius: 8))
          .accessibilityHidden(true)
      } else {
        Image(systemName: symbol)
          .foregroundStyle(.tint)
          .frame(width: 46, height: 46)
          .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 8))
          .accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 5) {
        Text(entry.title).font(.subheadline)
        Text(entry.date.formatted(date: showsDay ? .abbreviated : .omitted, time: .shortened))
          .font(.caption)
          .foregroundStyle(.secondary)
      }
    }
    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
    .contentShape(Rectangle())
  }

  private var symbol: String {
    switch entry.kind {
    case .artwork: "photo"
    case .novel: "book.closed"
    case .artist: "person"
    }
  }
}
