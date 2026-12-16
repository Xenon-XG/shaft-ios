import Foundation
import Observation
import PixShaftCore
import SwiftUI

@MainActor
@Observable
final class SearchLibrary {
  private static let key = "searchLibrary.v1"
  private let file = URL.applicationSupportDirectory.appending(path: "PixShaft/SearchHistory.json")
  private var history: SearchHistory?
  var failure: String?

  init() {
    loadIfNeeded()
  }

  func loadIfNeeded() {
    guard history == nil else { return }
    do {
      _ = try open()
    } catch {
      failure = error.localizedDescription
    }
  }

  func entries(in scope: SearchScope) -> [RememberedSearch] {
    history?.entries(in: scope) ?? []
  }

  func snapshot() -> [String: [RememberedSearch]] { history?.records ?? [:] }

  func backupSnapshot() throws -> [String: [RememberedSearch]] { try open().records }

  func merge(_ imported: [String: [RememberedSearch]]) throws {
    var updated = try open()
    try updated.merge(imported)
    history = updated
  }

  func record(_ query: String, in scope: SearchScope, options: SearchOptions? = nil) {
    modify { try $0.record(query, in: scope, options: options) }
  }

  func savePreset(_ query: String, options: SearchOptions, in scope: SearchScope) {
    modify { try $0.savePreset(query, options: options, in: scope) }
  }

  func options(for text: String, in scope: SearchScope, signedIn: Bool) -> SearchOptions {
    entries(in: scope).first { $0.text == text }?.restoredOptions(in: scope, signedIn: signedIn)
      ?? SearchOptions()
  }

  func toggleTag(_ name: String, translation: String?, in scope: SearchScope) {
    modify { try $0.toggleTag(name, translation: translation, in: scope) }
  }

  func togglePin(_ item: RememberedSearch, in scope: SearchScope) {
    modify { try $0.togglePin(item, in: scope) }
  }

  func delete(_ item: RememberedSearch, in scope: SearchScope) {
    modify { try $0.delete(item, in: scope) }
  }

  func clear(pinned: Bool) {
    modify { try $0.clear(pinned: pinned) }
  }

  private func open() throws -> SearchHistory {
    if let history { return history }
    let defaults = UserDefaults.standard
    let oldData = defaults.data(forKey: Self.key)
    let loaded = try SearchHistory(file: file, legacy: oldData)
    history = loaded
    if oldData != nil { defaults.removeObject(forKey: Self.key) }
    return loaded
  }

  private func modify(_ change: (inout SearchHistory) throws -> Void) {
    do {
      var updated = try open()
      try change(&updated)
      history = updated
    } catch {
      failure = error.localizedDescription
    }
  }
}

struct SearchHistoryButton: View {
  let scope: SearchScope
  let select: (String) -> Void
  @State private var showing = false

  var body: some View {
    Button {
      showing = true
    } label: {
      Label("搜索记录", systemImage: "clock")
    }
    .sheet(isPresented: $showing) {
      SearchHistorySheet(scope: scope) { text in
        showing = false
        select(text)
      }
    }
  }
}

private struct SearchHistorySheet: View {
  @Environment(SearchLibrary.self) private var library
  @Environment(\.dismiss) private var dismiss
  let scope: SearchScope
  let select: (String) -> Void
  @State private var deleting: RememberedSearch?
  @State private var filter = ""

  var body: some View {
    NavigationStack {
      List {
        let entries = library.entries(in: scope).filter {
          if case .query = PixivSearchInput($0.text) { true } else { false }
        }
        if entries.isEmpty {
          ShaftStatus(title: "还没有搜索记录", icon: "clock")
        } else if filter.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
          section("已固定", entries: entries.filter(\.pinned))
          section("最近搜索", entries: Array(entries.lazy.filter { !$0.pinned }.prefix(30)))
        } else {
          let content = PinnedContent(searches: [scope.rawValue: entries], artists: []).filtered(by: filter)
          if content.tags.isEmpty && content.history.isEmpty {
            ContentUnavailableView.search(text: filter)
          } else {
            section("已固定", entries: content.tags.map(\.search))
            section("搜索记录", entries: content.history.map(\.search))
          }
        }
      }
      .navigationTitle("搜索记录")
      .navigationBarTitleDisplayMode(.inline)
      .searchable(text: $filter, placement: .navigationBarDrawer(displayMode: .always), prompt: "查找全部记录和固定标签")
      .toolbar { Button("完成") { dismiss() } }
      .confirmationDialog(
        "删除这条搜索记录？",
        isPresented: Binding(
          get: { deleting != nil }, set: { if !$0 { deleting = nil } }
        ), titleVisibility: .visible, presenting: deleting
      ) { item in
        Button("删除", role: .destructive) {
          library.delete(item, in: scope)
          deleting = nil
        }
      } message: { item in
        Text(item.text)
      }
    }
  }

  @ViewBuilder
  private func section(_ title: String, entries: [RememberedSearch]) -> some View {
    if !entries.isEmpty {
      Section(title) {
        ForEach(entries) { item in
          HStack(spacing: 14) {
            Button {
              select(item.text)
            } label: {
              VStack(alignment: .leading, spacing: 3) {
                Text(item.text).foregroundStyle(.primary)
                if item.hasFilters {
                  Text("含筛选条件").font(.caption).foregroundStyle(.secondary)
                }
                if let translation = item.tagTranslation, !translation.isEmpty, translation != item.text {
                  Text(translation).font(.footnote).foregroundStyle(.secondary)
                }
              }
              .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            }
            Button {
              library.togglePin(item, in: scope)
            } label: {
              Label(item.pinned ? "取消固定" : "固定", systemImage: item.pinned ? "pin.slash" : "pin")
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
            }
          }
          .buttonStyle(.borderless)
          .swipeActions(allowsFullSwipe: false) {
            Button("删除", role: .destructive) { deleting = item }
          }
        }
      }
    }
  }
}
