import Foundation
import Observation
import PixShaftCore
import SwiftUI

@MainActor
@Observable
final class SearchLibrary {
  private static let key = "searchLibrary.v1"
  private var saved: [String: [RememberedSearch]]

  init() {
    let data = UserDefaults.standard.data(forKey: Self.key)
    saved =
      data.flatMap {
        try? JSONDecoder().decode([String: [RememberedSearch]].self, from: $0)
      } ?? [:]
  }

  func entries(in scope: SearchScope) -> [RememberedSearch] {
    saved[scope.rawValue] ?? []
  }

  func snapshot() -> [String: [RememberedSearch]] { saved }

  func merge(_ imported: [String: [RememberedSearch]]) {
    for scope in SearchScope.allCases {
      guard let backup = imported[scope.rawValue] else { continue }
      var combined: [RememberedSearch] = []
      var indices: [String: Int] = [:]
      for entry in entries(in: scope) + backup {
        let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { continue }
        if let index = indices[text] {
          combined[index].pinned = combined[index].pinned || entry.pinned
        } else {
          indices[text] = combined.count
          combined.append(RememberedSearch(text: text, pinned: entry.pinned))
        }
      }
      store(combined, for: scope)
    }
  }

  func record(_ query: String, in scope: SearchScope) {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    var entries = entries(in: scope)
    let pinned = entries.first(where: { $0.text == text })?.pinned ?? false
    entries.removeAll { $0.text == text }
    entries.insert(RememberedSearch(text: text, pinned: pinned), at: 0)
    store(entries, for: scope)
  }

  func togglePin(_ item: RememberedSearch, in scope: SearchScope) {
    var entries = entries(in: scope)
    guard let index = entries.firstIndex(where: { $0.id == item.id }) else { return }
    entries[index].pinned.toggle()
    store(entries, for: scope)
  }

  func delete(_ item: RememberedSearch, in scope: SearchScope) {
    store(entries(in: scope).filter { $0.id != item.id }, for: scope)
  }

  private func store(_ entries: [RememberedSearch], for scope: SearchScope) {
    var recent = 0
    saved[scope.rawValue] = entries.filter {
      if $0.pinned { return true }
      recent += 1
      return recent <= 30
    }
    if let data = try? JSONEncoder().encode(saved) {
      UserDefaults.standard.set(data, forKey: Self.key)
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
        section("最近搜索", entries: entries.filter { !$0.pinned })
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
