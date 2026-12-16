import PixShaftCore
import SwiftUI

struct BatchWorkList: Identifiable {
  enum Work: Identifiable {
    case artwork(Artwork)
    case novel(Novel)

    var id: Int64 {
      switch self {
      case .artwork(let item): item.id
      case .novel(let item): item.id
      }
    }

    var title: String {
      switch self {
      case .artwork(let item): item.title
      case .novel(let item): item.title
      }
    }

    var creator: String {
      switch self {
      case .artwork(let item): item.creator
      case .novel(let item): item.creator
      }
    }

    var thumbnail: URL? {
      switch self {
      case .artwork(let item): item.thumbnail
      case .novel(let item): item.cover
      }
    }

    var isBookmarked: Bool {
      switch self {
      case .artwork(let item): item.isBookmarked
      case .novel(let item): item.isBookmarked
      }
    }
  }

  let id = UUID()
  let works: [Work]
  let initialID: Int64?
  let content: BookmarkContent
  let ownBookmarks: Bool

  init(artworks: [Artwork], startingAt initialID: Int64? = nil, ownBookmarks: Bool = false) {
    works = artworks.map(Work.artwork)
    self.initialID = initialID
    content = .artwork
    self.ownBookmarks = ownBookmarks
  }

  init(novels: [Novel], startingAt initialID: Int64? = nil, ownBookmarks: Bool = false) {
    works = novels.map(Work.novel)
    self.initialID = initialID
    content = .novel
    self.ownBookmarks = ownBookmarks
  }
}

struct BatchWorkSelectionView: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(SessionStore.self) private var session
  @Environment(DownloadStore.self) private var downloads
  @Environment(NovelLibraryStore.self) private var novels
  @Environment(LibraryStore.self) private var library
  let list: BatchWorkList
  let managesReadLater: Bool
  @State private var selected: Set<Int64>
  @State private var pendingRemoval: Set<Int64>?
  @State private var operation: Task<Void, Never>?
  @State private var progress: Int?
  @State private var pending: BookmarkConfirmation?
  @State private var message: String?
  @State private var scope: UUID?

  private enum BookmarkAction: CaseIterable, Identifiable {
    case savePrivately, savePublicly, remove

    var id: Self { self }
    var enabled: Bool { self != .remove }
    var visibility: WorkVisibility { self == .savePublicly ? .publicOnly : .privateOnly }

    var title: String {
      switch self {
      case .savePrivately: "批量私密收藏"
      case .savePublicly: "批量公开收藏"
      case .remove: "批量取消收藏"
      }
    }
  }

  private struct BookmarkConfirmation {
    let action: BookmarkAction
    let changes: [PendingChange]
    let scope: UUID
  }

  init(list: BatchWorkList, managesReadLater: Bool = false) {
    self.list = list
    self.managesReadLater = managesReadLater
    _selected = State(initialValue: Set([list.initialID].compactMap { $0 }))
  }

  private var selectedWorks: [BatchWorkList.Work] { list.works.filter { selected.contains($0.id) } }
  private var bookmarkKind: PendingChange.Kind { list.content == .novel ? .novelBookmark : .artworkBookmark }

  var body: some View {
    List(list.works) { item in
      Button {
        if !selected.insert(item.id).inserted { selected.remove(item.id) }
      } label: {
        HStack(spacing: 12) {
          Image(systemName: selected.contains(item.id) ? "checkmark.circle.fill" : "circle")
            .foregroundStyle(ShaftTheme.accent).accessibilityHidden(true)
          if let cover = item.thumbnail {
            PixivImage(url: cover, maxPixels: 144, label: "", contentMode: .fill)
              .frame(width: 42, height: 48).clipShape(RoundedRectangle(cornerRadius: 8))
              .accessibilityHidden(true)
          }
          VStack(alignment: .leading, spacing: 4) {
            Text(item.title).foregroundStyle(.primary)
            if !item.creator.isEmpty {
              Text(item.creator).font(.footnote).foregroundStyle(.secondary)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          if session.user != nil && bookmarkState(item) {
            Image(systemName: "bookmark.fill").accessibilityLabel("已收藏")
          }
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .accessibilityAddTraits(selected.contains(item.id) ? .isSelected : [])
      .disabled(operation != nil)
    }
    .scrollContentBackground(.hidden)
    .background(ShaftTheme.background)
    .navigationTitle("批量选择")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .cancellationAction) { Button("完成") { dismiss() } }
      ToolbarItem(placement: .topBarTrailing) {
        Button(selected.count == list.works.count ? "清除选择" : "全选") {
          selected = selected.count == list.works.count ? [] : Set(list.works.map(\.id))
        }
        .disabled(operation != nil)
      }
    }
    .safeAreaInset(edge: .bottom) { actions }
    .confirmationDialog(
      "从稍后再看移除所选作品？", isPresented: Binding(
        get: { pendingRemoval != nil }, set: { if !$0 { pendingRemoval = nil } }),
      titleVisibility: .visible, presenting: pendingRemoval
    ) { ids in
      Button("移除 \(ids.count) 项", role: .destructive) {
        do {
          try library.remove(ids, from: list.content)
          dismiss()
        } catch {
          message = "无法移除所选作品，请重试。"
        }
      }
    } message: { _ in
      Text("已下载的文件、本地书库和 Pixiv 收藏会保留。")
    }
    .confirmationDialog(
      pending?.action.title ?? "批量收藏", isPresented: Binding(
        get: { pending != nil }, set: { if !$0 { pending = nil } }),
      titleVisibility: .visible, presenting: pending
    ) { confirmation in
      Button("确认（\(confirmation.changes.count) 项）", role: confirmation.action.enabled ? nil : .destructive) {
        queueBookmarks(confirmation)
      }
    } message: { confirmation in
      Text(confirmation.action.enabled
        ? "已收藏的作品会保留现有标签和可见性。"
        : "将选中的收藏从当前 Pixiv 账号中移除。")
    }
    .alert(
      "批量操作",
      isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })
    ) {
      Button("好", role: .cancel) { message = nil }
    } message: { Text(message ?? "") }
    .onAppear { if scope == nil { scope = session.revision } }
    .onChange(of: session.revision) { _, revision in
      if let scope, scope != revision {
        operation?.cancel()
        dismiss()
      }
    }
    .onDisappear { operation?.cancel() }
  }

  private var actions: some View {
    Group {
      if operation != nil {
        HStack(spacing: 14) {
          ProgressView(progress.map { "已处理 \($0) 项…" } ?? "保存收藏任务…")
          Button("取消") { operation?.cancel() }
        }
      } else {
        ViewThatFits(in: .horizontal) {
          HStack(spacing: 12) { availableActions }
          VStack(spacing: 8) { availableActions }
        }
        .disabled(selected.isEmpty)
      }
    }
    .frame(maxWidth: .infinity)
    .padding(12)
    .background(.regularMaterial)
  }

  @ViewBuilder private var availableActions: some View {
    Button(list.content == .novel ? "保存 \(selected.count) 篇到书库" : "下载 \(selected.count) 项原图") {
      saveSelected()
    }
    .buttonStyle(ShaftPrimaryButton())
    if managesReadLater {
      Button(role: .destructive) { pendingRemoval = selected } label: {
        Label("移出稍后再看", systemImage: "trash")
          .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
      }
      .accessibilityIdentifier("saved.removeSelected")
    }
    if session.user != nil {
      Menu {
        ForEach(BookmarkAction.allCases) { action in
          Button(action.title, role: action.enabled ? nil : .destructive) {
            confirmBookmarks(action)
          }
        }
      } label: {
        Label("收藏操作", systemImage: "bookmark").frame(minHeight: 48)
      }
    }
  }

  private func bookmarkState(_ work: BatchWorkList.Work) -> Bool {
    session.pendingChange(bookmarkKind, targetID: work.id)?.enabled
      ?? (bookmarkKind == .artworkBookmark ? session.committedHeart(for: work.id) : nil)
      ?? (list.ownBookmarks || work.isBookmarked)
  }

  private func confirmBookmarks(_ action: BookmarkAction) {
    guard let scope, scope == session.revision, session.user != nil else { return }
    let changes = selectedWorks.filter { bookmarkState($0) != action.enabled }.map { work in
      PendingChange(
        kind: bookmarkKind, targetID: work.id, enabled: action.enabled,
        bookmarkVisibility: action.visibility, onlyIfNeeded: true)
    }
    if changes.isEmpty {
      message = "选中的项目已是所选收藏状态。"
    } else {
      pending = BookmarkConfirmation(action: action, changes: changes, scope: scope)
    }
  }

  private func queueBookmarks(_ confirmation: BookmarkConfirmation) {
    guard operation == nil else { return }
    operation = Task {
      defer { operation = nil }
      do {
        try await session.enqueueBatch(confirmation.changes, for: confirmation.scope)
        if session.revision == confirmation.scope, !Task.isCancelled {
          message = "\(confirmation.changes.count) 项已加入收藏同步队列。"
        }
      } catch {
        if !Task.isCancelled { message = error.localizedDescription }
      }
    }
  }

  private func saveSelected() {
    guard operation == nil, let scope, scope == session.revision else { return }
    let works = selectedWorks
    progress = 0
    operation = Task {
      defer {
        progress = nil
        operation = nil
      }
      var saved = 0
      var failures: [String] = []
      for work in works {
        guard !Task.isCancelled, session.revision == scope else { break }
        do {
          try await save(work)
          saved += 1
          selected.remove(work.id)
        } catch is CancellationError {
          break
        } catch {
          if Task.isCancelled { break }
          failures.append(work.title)
        }
        progress = saved + failures.count
      }
      guard session.revision == scope else { return }
      let success = list.content == .novel ? "\(saved) 篇已在本地书库。" : "\(saved) 项已加入或已在下载队列中。"
      if Task.isCancelled {
        message = "操作已取消。" + success
      } else if failures.isEmpty {
        message = success
      } else {
        let names = failures.prefix(3).joined(separator: "、")
        message = success + " \(failures.count) 项失败，包括 \(names)。"
      }
    }
  }

  private func save(_ work: BatchWorkList.Work) async throws {
    switch work {
    case .artwork(let artwork):
      if let plan = try? ArtworkDownload(artwork: artwork, pages: artwork.pages) {
        try await downloads.add(plan)
      } else {
        let detail = try await session.request { try await session.client.artwork(id: artwork.id, access: $0) }
        let pages = try await session.client.pages(for: detail)
        try Task.checkCancellation()
        try await downloads.add(detail, pages: pages)
      }
    case .novel(let novel):
      if novels.entry(forPixivID: novel.id) != nil { return }
      let document = try await session.request { try await session.client.novelDocument(for: novel, access: $0) }
      try Task.checkCancellation()
      try novels.save(document, for: novel)
    }
  }
}
