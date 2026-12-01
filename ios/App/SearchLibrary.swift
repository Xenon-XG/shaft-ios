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

  func record(_ query: String, in scope: SearchScope) {
    modify { try $0.record(query, in: scope) }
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

  var body: some View {
    NavigationStack {
      List {
        let entries = library.entries(in: scope)
        if entries.isEmpty {
          ShaftStatus(title: "还没有搜索记录", icon: "clock")
        }
        section("已固定", entries: entries.filter(\.pinned))
        section("最近搜索", entries: Array(entries.lazy.filter { !$0.pinned }.prefix(30)))
      }
      .navigationTitle("搜索记录")
      .navigationBarTitleDisplayMode(.inline)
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
              Text(item.text)
                .foregroundStyle(.primary)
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
