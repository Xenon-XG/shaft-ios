import PixShaftCore
import SwiftUI

struct BookmarkEditorButton: View {
  let content: BookmarkContent
  let id: Int64
  let workTags: [String]
  var translations: [String: [String]]? = nil
  let onSave: () -> Void

  @State private var showingEditor = false

  var body: some View {
    Button {
      showingEditor = true
    } label: {
      Label("收藏选项", systemImage: "tag")
        .frame(minHeight: 48)
    }
    .sheet(isPresented: $showingEditor) {
      BookmarkEditor(
        content: content, id: id, workTags: workTags, translations: translations, onSave: onSave)
    }
  }
}

private struct BookmarkEditor: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(SessionStore.self) private var session
  @Environment(TagSynonymStore.self) private var synonyms
  let content: BookmarkContent
  let id: Int64
  let workTags: [String]
  let translations: [String: [String]]?
  let onSave: () -> Void
  @State private var visibility = WorkVisibility.privateOnly
  @State private var selected: Set<String> = []
  @State private var suggested: Set<String> = []
  @State private var field = ""
  @State private var loading = true
  @State private var saving = false
  @State private var error: String?

  private var kind: PendingChange.Kind {
    content == .artwork ? .artworkBookmark : .novelBookmark
  }

  var body: some View {
    NavigationStack {
      Form {
        Section("收藏范围") {
          Picker("收藏范围", selection: $visibility) {
            Text("私密").tag(WorkVisibility.privateOnly)
            Text("公开").tag(WorkVisibility.publicOnly)
          }
          .pickerStyle(.segmented)
        }
        Section("收藏标签") {
          HStack {
            TextField("输入标签", text: $field)
              .onSubmit(addTag)
            Button("添加") { addTag() }.disabled(cleanTag.isEmpty)
          }
          if loading { ProgressView("获取现有标签…") }
          ForEach(availableTags, id: \.self) { tag in
            Toggle(
              tag,
              isOn: Binding(
                get: { selected.contains(tag) },
                set: { included in
                  if included { selected.insert(tag) } else { selected.remove(tag) }
                }))
          }
        }
        if let error {
          Text(error).font(.footnote).foregroundStyle(.secondary)
        }
      }
      .disabled(loading || saving)
      .navigationTitle("收藏选项")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("取消") { dismiss() }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("保存收藏") { Task { await save() } }
            .disabled(saving || session.user == nil || loading)
        }
      }
      .task { await load() }
    }
  }

  private var cleanTag: String { field.trimmingCharacters(in: .whitespacesAndNewlines) }

  private var availableTags: [String] {
    let matched = synonyms.matches(tags: workTags, translations: translations).map(\.name)
    return Set(workTags).union(suggested).union(selected).union(matched).sorted()
  }

  private func addTag() {
    guard !cleanTag.isEmpty else { return }
    suggested.insert(cleanTag)
    selected.insert(cleanTag)
    field = ""
  }

  private func load() async {
    let scope = session.revision
    defer { loading = false }
    if let change = session.pendingChange(kind, targetID: id), change.enabled {
      visibility = change.bookmarkVisibility ?? .privateOnly
      selected = Set(change.bookmarkTags ?? [])
      suggested = selected
      return
    }
    do {
      let detail = try await session.request { access in
        guard let access else { throw PixivError.authenticationRequired }
        return try await session.client.bookmarkDetails(content, id: id, access: access)
      }
      guard !Task.isCancelled, session.revision == scope else { return }
      suggested.formUnion(detail.tags.map(\.name))
      selected = Set(detail.tags.filter(\.registered).map(\.name))
      if detail.isBookmarked, let scope = detail.visibility { visibility = scope }
    } catch {
      if !Task.isCancelled {
        self.error = "暂时无法获取现有标签。保存时将使用此处选中的标签。"
      }
    }
  }

  private func save() async {
    guard !saving else { return }
    saving = true
    defer { saving = false }
    let scope = session.revision
    let tags = selected.sorted()
    do {
      switch content {
      case .artwork:
        try await session.setBookmark(true, artworkID: id, visibility: visibility, tags: tags)
      case .novel:
        try await session.setNovelBookmark(true, novelID: id, visibility: visibility, tags: tags)
      }
      guard session.revision == scope else { return }
      onSave()
      dismiss()
    } catch {
      if session.revision == scope { self.error = error.localizedDescription }
    }
  }
}

struct BookmarkTagBrowser: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(SessionStore.self) private var session
  let userID: Int64
  let content: BookmarkContent
  let visibility: WorkVisibility
  @Binding var tag: String?

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        HStack(spacing: 16) {
          Button("全部标签") { select(nil) }
          Button("未分类") { select("未分類") }
        }
        .buttonStyle(.bordered)
        .padding(12)
        if session.user?.id == userID {
          PagedFeedView(
            feed: content, emptyMessage: "此收藏范围目前没有标签。",
            contentRevision: session.bookmarkRevision,
            loadPage: { content, cursor, access in
              try await session.client.bookmarkTags(
                content, userID: userID, visibility: visibility, cursor: cursor, access: access)
            }
          ) { tags in
            LazyVStack(spacing: 4) {
              ForEach(tags) { item in
                Button {
                  select(item.name)
                } label: {
                  HStack {
                    Text(item.name)
                    Spacer()
                    if let count = item.count {
                      Text(count.formatted()).foregroundStyle(.secondary)
                    }
                    if tag == item.name {
                      Image(systemName: "checkmark").accessibilityLabel("已选")
                    }
                  }
                  .frame(minHeight: 48)
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
              }
            }
          }
        }
      }
      .background(ShaftTheme.background)
      .navigationTitle("收藏标签")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("关闭") { dismiss() }
        }
      }
    }
  }

  private func select(_ name: String?) {
    tag = name
    dismiss()
  }
}
