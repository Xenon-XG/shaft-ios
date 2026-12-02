import PixShaftCore
import SwiftUI

struct CommentRoute: Hashable {
  let work: CommentWork
  var parent: WorkComment?
}

struct CommentView: View {
  @Environment(SessionStore.self) private var session
  let route: CommentRoute
  @State private var draft = ""
  @State private var updating = false
  @State private var revision = 0
  @State private var deleting: WorkComment?
  @State private var error: String?
  @FocusState private var focused: Bool

  private var query: CommentQuery {
    CommentQuery(route.work, parent: route.parent?.id)
  }

  var body: some View {
    VStack(spacing: 0) {
      if session.user != nil {
        if let parent = route.parent {
          row(parent, allowsReply: false)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .frame(maxWidth: 720)
        }
        PagedFeedView(
          feed: query, emptyMessage: "这里还没有评论。", contentRevision: revision,
          loadPage: session.client.comments
        ) { comments in
          LazyVStack(spacing: 12) {
            ForEach(comments) { comment in
              row(comment, allowsReply: route.parent == nil)
            }
          }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { composer }
      } else {
        ShaftSignInPrompt(title: "登录后查看和发送评论", icon: "bubble.left")
          .frame(maxHeight: .infinity)
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(ShaftTheme.background)
    .navigationTitle(route.parent == nil ? "评论" : "评论回复")
    .navigationBarTitleDisplayMode(.inline)
    .confirmationDialog(
      "删除这条评论？",
      isPresented: Binding(
        get: { deleting != nil }, set: { if !$0 { deleting = nil } }
      ), titleVisibility: .visible, presenting: deleting
    ) { comment in
      Button("删除", role: .destructive) {
        deleting = nil
        Task { await remove(comment) }
      }
    }
    .alert(
      "评论操作失败",
      isPresented: Binding(
        get: { error != nil }, set: { if !$0 { error = nil } }
      )
    ) {
      Button("好", role: .cancel) { error = nil }
    } message: {
      Text(error ?? "")
    }
  }

  private var composer: some View {
    HStack(alignment: .bottom, spacing: 10) {
      TextField(route.parent == nil ? "发表评论" : "回复评论", text: $draft, axis: .vertical)
        .lineLimit(1...4)
        .focused($focused)
        .padding(10)
        .frame(minHeight: 48)
        .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 17))
      Button {
        Task { await submit() }
      } label: {
        if updating {
          ProgressView().frame(minWidth: 48, minHeight: 48)
        } else {
          Label("发送", systemImage: "paperplane.fill")
            .labelStyle(.iconOnly)
            .frame(minWidth: 48, minHeight: 48)
        }
      }
      .disabled(updating || draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    .padding(.horizontal, 16)
    .padding(.vertical, 8)
    .frame(maxWidth: 720)
    .frame(maxWidth: .infinity)
    .background(ShaftTheme.surface)
    .overlay(alignment: .top) { Divider() }
  }

  private func row(_ comment: WorkComment, allowsReply: Bool) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      if let artist = comment.creator {
        NavigationLink(value: ArtistRoute(id: artist.id, name: artist.name)) {
          HStack(spacing: 10) {
            ArtistAvatar(url: artist.avatar, name: artist.name)
            Text(artist.name).font(.headline)
          }
          .frame(minHeight: 48)
        }
        .buttonStyle(.plain)
      }
      if let timestamp = comment.timestamp {
        Text(timestamp.formatted(date: .abbreviated, time: .shortened))
          .font(.caption)
          .foregroundStyle(ShaftTheme.muted)
      }
      if !comment.body.isEmpty {
        Text(comment.body).textSelection(.enabled)
      }
      if let stamp = comment.stamp {
        PixivImage(url: stamp, maxPixels: 240, label: "评论贴图")
          .frame(width: 96, height: 96)
          .clipShape(RoundedRectangle(cornerRadius: 12))
      }
      HStack(spacing: 18) {
        if allowsReply {
          NavigationLink(value: CommentRoute(work: route.work, parent: comment)) {
            Label(comment.hasReplies ? "查看回复" : "回复", systemImage: "arrowshape.turn.up.left")
              .frame(minHeight: 44)
          }
        }
        if let author = comment.creator?.id,
          author == session.user?.id && comment.id != route.parent?.id
        {
          Button("删除", role: .destructive) { deleting = comment }
            .frame(minHeight: 44)
        }
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 22))
  }

  private func submit() async {
    guard !updating else { return }
    let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    updating = true
    defer { updating = false }
    do {
      try await session.request { access in
        guard let access else { throw PixivError.authenticationRequired }
        try await session.client.postComment(text, on: query, access: access)
      }
      if draft.trimmingCharacters(in: .whitespacesAndNewlines) == text { draft = "" }
      focused = false
      revision += 1
    } catch {
      self.error = error.localizedDescription
    }
  }

  private func remove(_ comment: WorkComment) async {
    guard !updating, let author = comment.creator?.id, author == session.user?.id else { return }
    updating = true
    defer { updating = false }
    do {
      try await session.request { access in
        guard let access else { throw PixivError.authenticationRequired }
        try await session.client.removeComment(id: comment.id, from: route.work, access: access)
      }
      revision += 1
    } catch {
      self.error = error.localizedDescription
    }
  }
}
