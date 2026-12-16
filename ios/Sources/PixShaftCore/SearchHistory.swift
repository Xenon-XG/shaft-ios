import Foundation

public struct SearchHistory {
  private let file: URL
  public private(set) var records: [String: [RememberedSearch]]

  public init(file: URL, legacy: Data? = nil) throws {
    self.file = file
    let data: Data
    do {
      data = try Data(contentsOf: file)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      if let legacy {
        records = try JSONDecoder().decode([String: [RememberedSearch]].self, from: legacy)
        try write(records)
      } else {
        records = [:]
      }
      return
    }
    records = try JSONDecoder().decode([String: [RememberedSearch]].self, from: data)
  }

  public func entries(in scope: SearchScope) -> [RememberedSearch] {
    records[scope.rawValue] ?? []
  }

  public mutating func merge(_ imported: [String: [RememberedSearch]]) throws {
    var updated = records
    for scope in SearchScope.allCases {
      guard let backup = imported[scope.rawValue] else { continue }
      var combined: [RememberedSearch] = []
      var indices: [String: Int] = [:]
      for entry in entries(in: scope) + backup {
        let text = entry.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { continue }
        if let index = indices[text] {
          // A newer ordinary search must never overwrite a pinned preset.
          // Prefer local pins on conflict, but allow a backup to fill a
          // legacy pin that had no filter selection.
          let local = combined[index]
          let newer = (entry.updatedAt ?? .distantPast) > (local.updatedAt ?? .distantPast)
          if entry.pinned && !local.pinned ||
            entry.pinned == local.pinned && (
              (local.options == nil && local.exactTag != true) || (!local.pinned && newer)
            ) {
            combined[index].options = entry.options
            combined[index].exactTag = entry.exactTag
          }
          combined[index].pinned = local.pinned || entry.pinned
          combined[index].tagTranslation = combined[index].tagTranslation ?? entry.tagTranslation
          if let date = entry.updatedAt, date > (combined[index].updatedAt ?? .distantPast) {
            combined[index].updatedAt = date
          }
        } else {
          indices[text] = combined.count
          combined.append(RememberedSearch(
            text: text, pinned: entry.pinned, exactTag: entry.exactTag,
            tagTranslation: entry.tagTranslation, updatedAt: entry.updatedAt, options: entry.options))
        }
      }
      updated[scope.rawValue] = combined.sorted {
        ($0.updatedAt ?? .distantPast) > ($1.updatedAt ?? .distantPast)
      }
    }
    try save(updated)
  }

  public mutating func record(
    _ query: String, in scope: SearchScope, at date: Date = .now, options: SearchOptions? = nil
  ) throws {
    try update(query, in: scope, at: date) { entry in
      guard !entry.pinned, scope != .artist, let options else { return }
      entry.options = options == SearchOptions() ? nil : options
      entry.exactTag = nil
    }
  }

  /// Explicit save/update only: running the same query with new filters
  /// leaves the user's existing pin untouched.
  public mutating func savePreset(
    _ query: String, options: SearchOptions, in scope: SearchScope, at date: Date = .now
  ) throws {
    guard scope != .artist else { return }
    try update(query, in: scope, at: date) { entry in
      entry.pinned = true
      entry.options = options
      entry.exactTag = nil
    }
  }

  public mutating func toggleTag(
    _ name: String, translation: String?, in scope: SearchScope, at date: Date = .now
  ) throws {
    try update(name, in: scope, at: date) { entry in
      entry.pinned.toggle()
      entry.options = nil
      entry.exactTag = true
      entry.tagTranslation = translation ?? entry.tagTranslation
    }
  }

  public mutating func togglePin(_ item: RememberedSearch, in scope: SearchScope) throws {
    var entries = entries(in: scope)
    guard let index = entries.firstIndex(where: { $0.id == item.id }) else { return }
    entries[index].pinned.toggle()
    try save(entries, for: scope)
  }

  public mutating func delete(_ item: RememberedSearch, in scope: SearchScope) throws {
    try save(entries(in: scope).filter { $0.id != item.id }, for: scope)
  }

  public mutating func clear(pinned: Bool) throws {
    var updated = records
    for scope in SearchScope.allCases {
      updated[scope.rawValue]?.removeAll { $0.pinned == pinned }
    }
    try save(updated)
  }

  private mutating func update(
    _ query: String, in scope: SearchScope, at date: Date, change: (inout RememberedSearch) -> Void
  ) throws {
    let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    var entries = entries(in: scope)
    var entry = entries.first { $0.text == text } ?? RememberedSearch(text: text, pinned: false)
    entry.updatedAt = date
    change(&entry)
    entries.removeAll { $0.text == text }
    entries.insert(entry, at: 0)
    try save(entries, for: scope)
  }

  private mutating func save(_ entries: [RememberedSearch], for scope: SearchScope) throws {
    var updated = records
    updated[scope.rawValue] = entries
    try save(updated)
  }

  private mutating func save(_ updated: [String: [RememberedSearch]]) throws {
    guard updated != records else { return }
    try write(updated)
    records = updated
  }

  private func write(_ entries: [String: [RememberedSearch]]) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(entries).write(to: file, options: .atomic)
  }
}
