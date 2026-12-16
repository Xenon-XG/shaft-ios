import PixShaftCore
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct PinnedContentView: View {
  @Environment(SessionStore.self) private var session
  @Environment(SearchLibrary.self) private var searches
  @Environment(PinnedArtistStore.self) private var artists
  @State private var category: PinnedContent.Category
  @State private var query = ""
  @State private var clearCategory: PinnedContent.Category?
  @State private var showingExport = false
  @State private var importing = false
  @State private var importTask: Task<Void, Never>?
  @State private var jsonExport: BinaryExportFile?
  @State private var exportingJSON = false
  @State private var failure: String?

  init(initialCategory: PinnedContent.Category = .tags) {
    _category = State(initialValue: initialCategory)
  }

  var body: some View {
    let all = PinnedContent(searches: searches.snapshot(), artists: artists.artists)
    let filtered = all.filtered(by: query)
    List {
      if all.count(category) == 0 {
        emptyCategory
      } else if filtered.count(category) == 0 {
        ContentUnavailableView.search(text: query)
      } else {
        Section {
          switch category {
          case .tags: searchRows(filtered.tags)
          case .artists: artistRows(filtered.artists)
          case .history: searchRows(filtered.history)
          }
        } header: {
          let count = filtered.count(category)
          let total = all.count(category)
          Text(count == total ? "\(total) 项" : "\(count) / \(total) 项")
        }
      }
    }
    .safeAreaInset(edge: .top, spacing: 0) {
      Picker("内容类型", selection: $category) {
        ForEach(PinnedContent.Category.allCases, id: \.self) { category in
          Text(category.title).tag(category)
        }
      }
      .pickerStyle(.segmented)
      .padding(.horizontal, 16)
      .padding(.vertical, 8)
      .background(.bar)
    }
    .navigationTitle("我置顶的内容")
    .searchable(text: $query, prompt: "在列表内搜索")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          if PinnedContent.Category.allCases.contains(where: { all.count($0) > 0 }) {
            Button("导出列表", systemImage: "square.and.arrow.up") { showingExport = true }
          }
          if category == .artists {
            Button("合并画师 JSON 备份") { importing = true }
            Button("备份置顶画师为 JSON") { prepareJSONExport() }.disabled(all.artists.isEmpty)
          }
          Button("删除全部\(category.title)", role: .destructive) { clearCategory = category }
            .disabled(all.count(category) == 0)
        } label: {
          if importTask != nil {
            ProgressView().accessibilityLabel("正在导入置顶画师")
          } else {
            Label("置顶内容选项", systemImage: "ellipsis.circle")
          }
        }
        .disabled(importTask != nil)
      }
    }
    .confirmationDialog(
      "删除全部\(clearCategory?.title ?? category.title)？",
      isPresented: Binding(get: { clearCategory != nil }, set: { if !$0 { clearCategory = nil } }),
      titleVisibility: .visible, presenting: clearCategory
    ) { selected in
      Button("删除\(selected.title)", role: .destructive) { clear(selected) }
    } message: { selected in
      Text("将删除设备上的全部\(selected.title)，包括当前筛选未显示的项目。")
    }
    .sheet(isPresented: $showingExport) {
      NavigationStack {
        PinnedContentExportView(all: all, filtered: filtered, initialCategory: category, query: query)
      }
    }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
      switch result {
      case .success(let url): mergeBackup(at: url)
      case .failure(let error): failure = error.localizedDescription
      }
    }
    .fileExporter(
      isPresented: $exportingJSON, document: jsonExport, contentType: .json,
      defaultFilename: "Shaft-Pinned-Artists"
    ) { result in
      if case .failure(let error) = result { failure = error.localizedDescription }
      jsonExport = nil
    }
    .alert("置顶内容操作失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("好", role: .cancel) { failure = nil }
    } message: { Text(failure ?? "") }
    .onDisappear { importTask?.cancel() }
  }

  private var emptyCategory: some View {
    let message = switch category {
    case .tags: "长按作品标签即可置顶，也可以在搜索记录里固定常用搜索。"
    case .artists: "在画师主页点按图钉即可置顶。"
    case .history: "作品、小说和画师搜索会保存在这里。"
    }
    return ContentUnavailableView("还没有\(category.title)", systemImage: "pin", description: Text(message))
  }

  private func searchRows(_ rows: [PinnedContent.SearchEntry]) -> some View {
    ForEach(rows) { entry in
      NavigationLink {
        savedSearch(entry)
      } label: {
        VStack(alignment: .leading, spacing: 4) {
          Text(entry.search.text).font(.headline)
          if let translation = entry.search.tagTranslation, translation != entry.search.text {
            Text(translation).font(.subheadline).foregroundStyle(.secondary)
          }
          Text(entry.scopeTitle + (entry.search.hasFilters ? " · 含筛选条件" : ""))
            .font(.caption).foregroundStyle(.secondary)
        }
        .frame(minHeight: 44)
      }
      .contextMenu {
        Button("复制搜索词", systemImage: "doc.on.doc") {
          UIPasteboard.general.string = entry.search.text
        }
        if let translation = entry.search.tagTranslation, translation != entry.search.text {
          Button("复制译名", systemImage: "doc.on.doc") { UIPasteboard.general.string = translation }
        }
      }
      .swipeActions(allowsFullSwipe: false) {
        Button(entry.search.pinned ? "取消置顶" : "置顶") {
          searches.togglePin(entry.search, in: entry.scope)
        }
        .tint(ShaftTheme.accent)
        if !entry.search.pinned {
          Button("删除", role: .destructive) { searches.delete(entry.search, in: entry.scope) }
        }
      }
    }
  }

  @ViewBuilder private func savedSearch(_ entry: PinnedContent.SearchEntry) -> some View {
    if entry.search.exactTag == true, entry.search.options == nil, entry.scope != .artist {
      TagSearchResults(tag: entry.search.text, novel: entry.scope == .novel)
    } else {
      let options = entry.search.restoredOptions(in: entry.scope, signedIn: session.user != nil)
      switch entry.scope {
      case .artwork: SearchView(query: entry.search.text, options: options)
      case .novel: NovelsView(query: entry.search.text, options: options)
      case .artist: ArtistSearchView(query: entry.search.text)
      }
    }
  }

  private func artistRows(_ rows: [PinnedArtist]) -> some View {
    ForEach(rows) { artist in
      NavigationLink(value: ArtistRoute(id: artist.id, name: artist.name)) {
        HStack(spacing: 12) {
          ArtistAvatar(url: artist.avatar, name: artist.name)
          VStack(alignment: .leading, spacing: 4) {
            Text(artist.name).font(.headline)
            Text("UID \(artist.id)").font(.caption).foregroundStyle(.secondary)
          }
        }
        .frame(minHeight: 48)
      }
      .contextMenu {
        Button("复制 UID", systemImage: "doc.on.doc") { UIPasteboard.general.string = String(artist.id) }
      }
      .swipeActions(allowsFullSwipe: false) {
        Button("取消置顶", role: .destructive) {
          do { try artists.remove(artist.id) } catch { failure = error.localizedDescription }
        }
      }
    }
  }

  private func clear(_ selected: PinnedContent.Category) {
    switch selected {
    case .tags: searches.clear(pinned: true)
    case .history: searches.clear(pinned: false)
    case .artists:
      do { try artists.clear() } catch { failure = error.localizedDescription }
    }
  }

  private func prepareJSONExport() {
    do {
      jsonExport = BinaryExportFile(data: try PinnedArtistsBackup.export(artists.artists))
      exportingJSON = true
    } catch {
      failure = error.localizedDescription
    }
  }

  private func mergeBackup(at url: URL) {
    guard importTask == nil else { return }
    importTask = Task {
      defer { importTask = nil }
      do {
        let imported = try await Task.detached(priority: .utility) {
          let access = url.startAccessingSecurityScopedResource()
          defer { if access { url.stopAccessingSecurityScopedResource() } }
          let data = try Data(contentsOf: url, options: .mappedIfSafe)
          return try PinnedArtistsBackup.restore(data, into: [])
        }.value
        try Task.checkCancellation()
        try artists.merge(imported)
      } catch {
        if !Task.isCancelled { failure = error.localizedDescription }
      }
    }
  }
}

private struct PinnedContentExportView: View {
  @Environment(\.dismiss) private var dismiss
  let all: PinnedContent
  let filtered: PinnedContent
  let query: String
  @State private var categories: Set<PinnedContent.Category>
  @State private var filteredOnly: Bool
  @State private var format: PinnedContent.Format = .text
  @State private var export: BinaryExportFile?
  @State private var exporting = false
  @State private var copied = false
  @State private var failure: String?

  init(all: PinnedContent, filtered: PinnedContent, initialCategory: PinnedContent.Category, query: String) {
    self.all = all
    self.filtered = filtered
    self.query = query
    let filter = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
      && PinnedContent.Category.allCases.contains { filtered.count($0) > 0 }
    let content = filter ? filtered : all
    let available = PinnedContent.Category.allCases.filter { content.count($0) > 0 }
    _filteredOnly = State(initialValue: filter)
    _categories = State(initialValue: available.contains(initialCategory) ? [initialCategory] : Set(available))
  }

  private var content: PinnedContent { filteredOnly ? filtered : all }
  private var count: Int { categories.reduce(0) { $0 + content.count($1) } }

  var body: some View {
    Form {
      if !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        Toggle("仅导出当前筛选结果", isOn: $filteredOnly)
      }
      Section("内容") {
        ForEach(PinnedContent.Category.allCases, id: \.self) { category in
          Toggle(isOn: Binding(
            get: { categories.contains(category) },
            set: { if $0 { categories.insert(category) } else { categories.remove(category) } }
          )) {
            Text("\(category.title)（\(content.count(category))）")
          }
        }
      }
      Picker("格式", selection: $format) {
        Text("TXT").tag(PinnedContent.Format.text)
        Text("XML").tag(PinnedContent.Format.xml)
      }
      Section {
        Button("保存 \(count) 项到文件", systemImage: "square.and.arrow.down") {
          export = BinaryExportFile(data: Data(formatted.utf8))
          exporting = true
        }
        Button(copied ? "已复制" : "复制内容", systemImage: copied ? "checkmark" : "doc.on.doc") {
          UIPasteboard.general.string = formatted
          copied = true
        }
        ShareLink(item: formatted)
      }
      .disabled(count == 0)
    }
    .navigationTitle("导出列表")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
    }
    .fileExporter(
      isPresented: $exporting, document: export, contentType: format == .xml ? .xml : .plainText,
      defaultFilename: "Shaft-Pinned-Content"
    ) { result in
      if case .failure(let error) = result { failure = error.localizedDescription }
      export = nil
    }
    .onChange(of: format) { _, _ in copied = false }
    .onChange(of: categories) { _, _ in copied = false }
    .onChange(of: filteredOnly) { _, _ in copied = false }
    .alert("导出失败", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
      Button("好", role: .cancel) { failure = nil }
    } message: { Text(failure ?? "") }
  }

  private var formatted: String { content.formatted(as: format, categories: categories) }
}
