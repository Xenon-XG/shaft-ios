import Foundation
import Observation
import PixShaftCore
import SwiftUI
import UniformTypeIdentifiers

@MainActor
@Observable
final class TagSynonymStore {
  var enabled = UserDefaults.standard.bool(forKey: "tagSynonyms.enabled.v1") {
    didSet { UserDefaults.standard.set(enabled, forKey: "tagSynonyms.enabled.v1") }
  }
  private(set) var dictionary = TagSynonymDictionary()
  private var loadTask: Task<TagSynonymDictionary, Error>?
  var loading: Bool { loadTask != nil }
  private(set) var error: String?
  private var loaded = false
  private let file = URL.applicationSupportDirectory.appending(path: "PixShaft/Synonyms.json")

  func load() async {
    do { _ = try await loadedDictionary() }
    catch { self.error = error.localizedDescription }
  }

  func customSnapshot() async throws -> TagSynonymDictionary? {
    guard FileManager.default.fileExists(atPath: file.path) else { return nil }
    return try await loadedDictionary()
  }

  func restore(_ incoming: TagSynonymDictionary) async throws {
    let current = try await loadedDictionary()
    try save(current.merging(incoming))
  }

  private func loadedDictionary() async throws -> TagSynonymDictionary {
    if loaded { return dictionary }
    if let loadTask {
      let result = try await loadTask.value
      return loaded ? dictionary : result
    }
    let file = file
    let task = Task.detached(priority: .utility) {
      if FileManager.default.fileExists(atPath: file.path) {
        return try TagSynonymDictionary.read(Data(contentsOf: file, options: .mappedIfSafe))
      }
      return try TagSynonymDictionary.bundled()
    }
    loadTask = task
    defer { loadTask = nil }
    let result = try await task.value
    if !loaded {
      dictionary = result
      loaded = true
      error = nil
    }
    return dictionary
  }

  func matches(tags: [String], translations: [String: [String]]?) -> [TagSynonymDictionary.Target] {
    guard enabled else { return [] }
    return dictionary.matching(tags, translations: translations ?? [:])
  }

  func merge(_ incoming: TagSynonymDictionary) throws { try save(dictionary.merging(incoming)) }

  func update(_ target: TagSynonymDictionary.Target, replacing name: String) throws {
    var entries = dictionary.targets
    if let index = entries.firstIndex(where: { $0.name == name }) {
      entries[index] = target
    } else {
      entries.append(target)
    }
    try save(TagSynonymDictionary(targets: entries))
  }

  func remove(_ target: TagSynonymDictionary.Target) throws {
    try save(TagSynonymDictionary(targets: dictionary.targets.filter { $0.name != target.name }))
  }

  private func save(_ value: TagSynonymDictionary) throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try value.encoded().write(to: file, options: .atomic)
    dictionary = value
    loaded = true
    error = nil
  }
}

struct TagSynonymSettingsView: View {
  @Environment(TagSynonymStore.self) private var store
  @State private var query = ""
  @State private var editing: TagSynonymDictionary.Target?
  @State private var deleting: TagSynonymDictionary.Target?
  @State private var importing = false
  @State private var importTask: Task<Void, Never>?
  @State private var exporting = false
  @State private var exportFile: BinaryExportFile?
  @State private var failure: String?

  var body: some View {
    @Bindable var store = store
    let targets = visibleTargets
    List {
      Section {
        Toggle("在作品和收藏中匹配同义词", isOn: $store.enabled)
        if store.loading || importTask != nil {
          ProgressView("加载词典…")
        } else if let error = store.error {
          ShaftStatus(title: "词典加载失败", icon: "text.book.closed", message: error) {
            Task { await store.load() }
          }
        }
      }
      Section("目标标签") {
        ForEach(targets) { target in
          Button { editing = target } label: {
            HStack(spacing: 12) {
              Text(target.name)
              Spacer()
              Text("\(target.synonyms.count)").foregroundStyle(.secondary)
                .accessibilityLabel("\(target.synonyms.count) 个同义词")
              Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }
            .frame(minHeight: 40)
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .swipeActions(allowsFullSwipe: false) {
            Button("删除", role: .destructive) { deleting = target }
          }
        }
        if targets.isEmpty && !store.loading && store.error == nil {
          Text(query.isEmpty ? "词典为空" : "没有匹配的标签").foregroundStyle(.secondary)
        }
      }
    }
    .navigationTitle("同义词词典")
    .searchable(text: $query, prompt: "目标标签、同义词或备注")
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        Button { editing = .init(name: "") } label: { Label("添加目标标签", systemImage: "plus") }
        Menu {
          Button("导入 Android 或 iOS 词典") { importing = true }
          Button("导出当前词典") { export() }
          Button("合并内置词典") { mergeBuiltIn() }
        } label: { Label("词典选项", systemImage: "ellipsis.circle") }
      }
    }
    .disabled(store.loading || importTask != nil)
    .task { await store.load() }
    .onDisappear { importTask?.cancel() }
    .sheet(item: $editing) { target in TagSynonymEditor(target: target) }
    .confirmationDialog(
      "删除该目标标签及其同义词？",
      isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
      titleVisibility: .visible, presenting: deleting
    ) { target in
      Button("删除", role: .destructive) {
        do { try store.remove(target) } catch { failure = error.localizedDescription }
      }
    } message: { target in Text(target.name) }
    .fileImporter(isPresented: $importing, allowedContentTypes: [.json]) { result in
      switch result {
      case .success(let url):
        merge {
          let access = url.startAccessingSecurityScopedResource()
          defer { if access { url.stopAccessingSecurityScopedResource() } }
          return try TagSynonymDictionary.read(Data(contentsOf: url, options: .mappedIfSafe))
        }
      case .failure(let error): failure = error.localizedDescription
      }
    }
    .fileExporter(
      isPresented: $exporting, document: exportFile, contentType: .json,
      defaultFilename: "Shaft-SynonymDict"
    ) { result in
      if case .failure(let error) = result { failure = error.localizedDescription }
      exportFile = nil
    }
    .alert(
      "词典操作失败",
      isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })
    ) {
      Button("好", role: .cancel) { failure = nil }
    } message: { Text(failure ?? "") }
  }

  private var visibleTargets: [TagSynonymDictionary.Target] {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { return store.dictionary.targets }
    return store.dictionary.targets.filter { target in
      target.name.localizedStandardContains(text) || target.synonyms.contains { alias in
        alias.name.localizedStandardContains(text) || alias.remark?.localizedStandardContains(text) == true
      }
    }
  }

  private func mergeBuiltIn() { merge { try TagSynonymDictionary.bundled() } }

  private func merge(_ read: @escaping @Sendable () throws -> TagSynonymDictionary) {
    guard importTask == nil else { return }
    importTask = Task {
      defer { importTask = nil }
      do {
        let incoming = try await Task.detached(priority: .utility) { try read() }.value
        try Task.checkCancellation()
        try store.merge(incoming)
      } catch {
        if !Task.isCancelled { failure = error.localizedDescription }
      }
    }
  }

  private func export() {
    do {
      exportFile = BinaryExportFile(data: try store.dictionary.encoded())
      exporting = true
    } catch { failure = error.localizedDescription }
  }
}

private struct TagSynonymEditor: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(TagSynonymStore.self) private var store
  let target: TagSynonymDictionary.Target
  @State private var name: String
  @State private var aliases: [TagSynonymDictionary.Alias]
  @State private var alias = ""
  @State private var remark = ""
  @State private var error: String?

  init(target: TagSynonymDictionary.Target) {
    self.target = target
    _name = State(initialValue: target.name)
    _aliases = State(initialValue: target.synonyms)
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("目标标签") {
          TextField("标签名（无空格）", text: $name).autocorrectionDisabled()
        }
        Section("同义词") {
          TextField("同义词", text: $alias).autocorrectionDisabled()
          TextField("备注（可选）", text: $remark)
          Button("添加同义词") { addAlias() }.disabled(cleanAlias.isEmpty)
          ForEach(aliases) { item in
            VStack(alignment: .leading, spacing: 4) {
              Text(item.name)
              if let remark = item.remark { Text(remark).font(.caption).foregroundStyle(.secondary) }
            }
          }
          .onDelete { aliases.remove(atOffsets: $0) }
        }
        if let error { Text(error).font(.footnote).foregroundStyle(.secondary) }
      }
      .navigationTitle(target.name.isEmpty ? "添加目标标签" : "编辑目标标签")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存") { save() }.disabled(!TagSynonymDictionary.validTarget(name))
        }
      }
    }
  }

  private var cleanAlias: String { alias.trimmingCharacters(in: .whitespacesAndNewlines) }

  private func addAlias() {
    let cleanRemark = remark.trimmingCharacters(in: .whitespacesAndNewlines)
    if !aliases.contains(where: { $0.name.caseInsensitiveCompare(cleanAlias) == .orderedSame }) {
      aliases.append(.init(name: cleanAlias, remark: cleanRemark.isEmpty ? nil : cleanRemark))
    }
    alias = ""
    remark = ""
  }

  private func save() {
    if !cleanAlias.isEmpty { addAlias() }
    do {
      try store.update(.init(name: name, synonyms: aliases), replacing: target.name)
      dismiss()
    } catch { self.error = error.localizedDescription }
  }
}
