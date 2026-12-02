import PixShaftCore
import SwiftUI

struct CompanionServicesView: View {
  @State private var fanbox = FanboxConnection()
  @State private var showsComic = false

  var body: some View {
    VStack(spacing: 0) {
      Picker("作品服务", selection: $showsComic) {
        Text("FANBOX").tag(false)
        Text("pixiv COMIC").tag(true)
      }
      .pickerStyle(.segmented)
      .frame(minHeight: 48)
      .padding(.horizontal, 20)
      .frame(maxWidth: 720)
      if showsComic { ComicCatalogView() } else { FanboxCreatorsView() }
    }
    .background(ShaftTheme.background)
    .navigationTitle("FANBOX 与 COMIC")
    .environment(fanbox)
  }
}

private struct FanboxCreatorsView: View {
  @Environment(SessionStore.self) private var session
  @State private var creators: [FanboxCreator] = []
  @State private var failure: String?
  @State private var loading = true
  @State private var retry = 0
  @State private var input = ""
  @State private var selected: String?
  @State private var invalidInput = false

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        NavigationLink {
          FanboxFollowingView()
        } label: {
          Label("FANBOX 关注动态", systemImage: "person.2").frame(minHeight: 48)
        }
        TextField("FANBOX 创作者 ID 或链接", text: $input)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .submitLabel(.search)
          .padding(12)
          .frame(minHeight: 48)
          .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 17))
          .onSubmit {
            if let id = FanboxCreator.identifier(from: input) {
              selected = id
            } else {
              invalidInput = true
            }
          }
        if loading && creators.isEmpty {
          ProgressView("加载创作者…").frame(maxWidth: .infinity, minHeight: 180)
        } else if let failure {
          ShaftStatus(title: "FANBOX 加载失败", icon: "wifi.exclamationmark", message: failure) {
            retry += 1
          }
        } else if creators.isEmpty {
          ShaftStatus(title: "暂时没有推荐创作者", icon: "person.2")
        } else {
          ForEach(creators) { creator in
            NavigationLink {
              FanboxProfileView(creatorID: creator.id, creator: creator)
            } label: {
              VStack(alignment: .leading, spacing: 8) {
                ServiceCover(url: creator.cover, height: 125)
                HStack(spacing: 10) {
                  ServiceCover(url: creator.avatar, height: 38)
                    .frame(width: 38)
                    .clipShape(Circle())
                  Text(creator.name).font(ShaftTheme.title(17, relativeTo: .headline))
                  Spacer()
                  Image(systemName: "chevron.right").foregroundStyle(ShaftTheme.muted)
                }
              }
              .padding(12)
              .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 22))
            }
            .buttonStyle(.plain)
          }
        }
      }
      .padding(20)
      .frame(maxWidth: 720)
      .frame(maxWidth: .infinity)
    }
    .refreshable { await load() }
    .task(id: retry) { await load() }
    .navigationDestination(item: $selected) { id in
      FanboxProfileView(creatorID: id, creator: creators.first(where: { $0.id == id }))
    }
    .alert("无法识别创作者链接", isPresented: $invalidInput) {
      Button("好", role: .cancel) {}
    }
  }

  private func load() async {
    loading = true
    defer { loading = false }
    failure = nil
    do {
      let result = try await session.client.fanboxRecommendations()
      try Task.checkCancellation()
      creators = result
    } catch {
      if !Task.isCancelled { failure = error.localizedDescription }
    }
  }
}

private struct FanboxFollowingView: View {
  @Environment(FanboxConnection.self) private var fanbox
  @Environment(SessionStore.self) private var session
  @State private var connecting = false
  @State private var confirmingSignOut = false

  var body: some View {
    Group {
      if fanbox.clearing {
        ProgressView("正在退出…").frame(maxWidth: .infinity, maxHeight: .infinity)
      } else if let access = fanbox.access {
        PagedFeedView(
          feed: fanbox.revision, emptyMessage: "最近没有关注的创作者投稿。", usesAccount: false,
          loadPage: { revision, cursor, _ in
            let page = try await session.client.fanboxFollowing(access: access, cursor: cursor)
            guard revision == fanbox.revision else { throw CancellationError() }
            return page
          }
        ) { posts in
          LazyVStack(spacing: 12) {
            ForEach(posts) { post in
              NavigationLink {
                FanboxPostView(post: post, access: access)
              } label: {
                FanboxPostCard(post: post)
              }
              .buttonStyle(.plain)
            }
          }
        }
        .id(fanbox.revision)
      } else {
        VStack(spacing: 16) {
          ShaftStatus(
            title: "登录 FANBOX 后查看关注动态", icon: "person.2",
            message: "登录在 FANBOX 的官方页面完成。")
          Button("登录 FANBOX") { connecting = true }
            .buttonStyle(ShaftPrimaryButton())
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(20)
      }
    }
    .navigationTitle("FANBOX 关注动态")
    .background(ShaftTheme.background)
    .toolbar {
      if fanbox.access != nil {
        ToolbarItem(placement: .topBarTrailing) {
          Menu {
            Button("重新登录 FANBOX") { connecting = true }
            Button("退出 FANBOX", role: .destructive) { confirmingSignOut = true }
          } label: { Label("FANBOX 账号", systemImage: "person.crop.circle") }
        }
      }
    }
    .task { await fanbox.reload() }
    .sheet(isPresented: $connecting, onDismiss: { Task { await fanbox.reload() } }) {
      FanboxLoginSheet(websiteData: fanbox.websiteData)
    }
    .confirmationDialog("退出 FANBOX？", isPresented: $confirmingSignOut, titleVisibility: .visible) {
      Button("退出", role: .destructive) { Task { await fanbox.signOut() } }
    }
  }
}

private struct FanboxProfileView: View {
  @Environment(SessionStore.self) private var session
  let creatorID: String
  let creator: FanboxCreator?
  @State private var posts: [FanboxPost] = []
  @State private var plans: [FanboxPlan] = []
  @State private var error: String?
  @State private var retry = 0
  @State private var loading = true
  @State private var browser: BrowserPage?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        if let description = creator?.description, !description.isEmpty {
          Text(description).textSelection(.enabled)
        }
        if let url = FanboxCreator.profileURL(id: creatorID) {
          Button {
            browser = BrowserPage(url: url)
          } label: {
            Label("打开 FANBOX 主页", systemImage: "safari").frame(minHeight: 48)
          }
        }
        if loading && posts.isEmpty && plans.isEmpty {
          ProgressView("加载投稿及方案…").frame(maxWidth: .infinity, minHeight: 180)
        }
        if let error {
          ShaftStatus(title: "部分 FANBOX 内容加载失败", icon: "wifi.exclamationmark", message: error) {
            retry += 1
          }
        }
        if !plans.isEmpty {
          Text("赞助方案").font(ShaftTheme.title(21, relativeTo: .title2))
          ForEach(plans) { plan in planCard(plan) }
        }
        if !posts.isEmpty {
          Text("最新投稿").font(ShaftTheme.title(21, relativeTo: .title2))
          LazyVStack(spacing: 12) {
            ForEach(posts) { post in
              NavigationLink {
                FanboxPostView(post: post)
              } label: {
                FanboxPostCard(post: post)
              }
              .buttonStyle(.plain)
            }
          }
        } else if !loading && error == nil {
          ShaftStatus(title: "此创作者暂时没有可展示的投稿", icon: "doc.text")
        }
      }
      .padding(20)
      .frame(maxWidth: 720)
      .frame(maxWidth: .infinity)
    }
    .background(ShaftTheme.background)
    .navigationTitle(creator?.name ?? creatorID)
    .sheet(item: $browser) { item in
      ServiceBrowser(url: item.url) { browser = nil }.ignoresSafeArea()
    }
    .refreshable { await load() }
    .task(id: retry) { await load() }
  }

  private func planCard(_ plan: FanboxPlan) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(plan.title ?? "赞助方案").font(.headline)
      if let fee = plan.fee {
        Text(fee.formatted(.currency(code: "JPY")) + " / 月")
          .foregroundStyle(ShaftTheme.muted)
      }
      if let description = plan.description, !description.isEmpty {
        Text(description).font(.subheadline)
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 22))
  }

  private func load() async {
    loading = true
    defer { loading = false }
    error = nil
    async let loadedPosts = session.client.fanboxPosts(creatorID: creatorID)
    async let loadedPlans = session.client.fanboxPlans(creatorID: creatorID)
    do {
      let result = try await loadedPosts
      try Task.checkCancellation()
      posts = result
    } catch {
      if !Task.isCancelled { self.error = error.localizedDescription }
    }
    do {
      let result = try await loadedPlans
      try Task.checkCancellation()
      plans = result
    } catch {
      if !Task.isCancelled { self.error = error.localizedDescription }
    }
  }
}

private struct FanboxPostCard: View {
  let post: FanboxPost

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      if let image = post.image { ServiceCover(url: image, height: 150) }
      Text(post.title ?? "FANBOX 投稿").font(.headline)
      if let creator = post.creatorName, !creator.isEmpty {
        Text(creator).font(.caption).foregroundStyle(ShaftTheme.muted)
      }
      if post.isRestricted == true {
        Label("赞助后阅读", systemImage: "lock")
          .font(.subheadline)
          .foregroundStyle(ShaftTheme.muted)
      } else if let excerpt = post.excerpt, !excerpt.isEmpty {
        Text(excerpt).font(.subheadline).lineLimit(3)
      }
      if let date = post.publishedDatetime, date.count >= 10 {
        Text(String(date.prefix(10))).font(.footnote).foregroundStyle(ShaftTheme.muted)
      }
    }
    .padding(14)
    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
    .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 22))
  }

}

private struct FanboxPostView: View {
  @Environment(SessionStore.self) private var session
  let post: FanboxPost
  var access: FanboxAccess? = nil
  @State private var detail: FanboxPost?
  @State private var comments: [FanboxComment] = []
  @State private var commentsFailed = false
  @State private var failure: String?
  @State private var retry = 0
  @State private var loading = false
  @State private var browser: BrowserPage?

  private var current: FanboxPost { detail ?? post }

  var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 16) {
        header
        if detail == nil && failure == nil {
          ProgressView("加载投稿…").frame(maxWidth: .infinity, minHeight: 120)
        }
        if let failure {
          ShaftStatus(title: "投稿加载失败", icon: "wifi.exclamationmark", message: failure) {
            retry += 1
          }
        }
        let content = current.content
        if current.isRestricted == true {
          Label("赞助后阅读", systemImage: "lock")
        } else if content.isEmpty, let excerpt = current.excerpt, !excerpt.isEmpty {
          Text(excerpt).textSelection(.enabled)
        } else {
          ForEach(content.indices, id: \.self) { index in
            contentView(content[index])
          }
        }
        if let url = current.url ?? post.url {
          Button {
            browser = BrowserPage(url: url)
          } label: {
            Label("在 FANBOX 打开", systemImage: "safari").frame(minHeight: 48)
          }
        }
        if current.isRestricted == false && (!comments.isEmpty || commentsFailed) {
          Text("评论").font(ShaftTheme.title(21, relativeTo: .title2))
          if commentsFailed {
            ShaftStatus(title: "评论加载失败", icon: "bubble.left") {
              retry += 1
            }
          }
          ForEach(comments) { comment in
            VStack(alignment: .leading, spacing: 10) {
              commentRow(comment)
              ForEach(comment.responses) { reply in
                commentRow(reply).padding(.leading, 18)
              }
            }
            .padding(.vertical, 6)
          }
        }
      }
      .padding(20)
      .frame(maxWidth: 720)
      .frame(maxWidth: .infinity)
    }
    .background(ShaftTheme.background)
    .navigationTitle("FANBOX 投稿")
    .navigationBarTitleDisplayMode(.inline)
    .sheet(item: $browser) { item in
      ServiceBrowser(url: item.url) { browser = nil }.ignoresSafeArea()
    }
    .refreshable { await load() }
    .task(id: retry) { await load() }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 10) {
      if let image = current.image { ServiceCover(url: image, height: 170) }
      Text(current.title ?? "FANBOX 投稿").font(ShaftTheme.title(26, relativeTo: .title))
      if let author = current.creatorName { Text(author).font(.headline) }
      if let date = current.publishedDatetime, date.count >= 10 {
        Text(String(date.prefix(10))).font(.subheadline).foregroundStyle(ShaftTheme.muted)
      }
      if !current.tagNames.isEmpty {
        Text(current.tagNames.map { "#\($0)" }.joined(separator: "  "))
          .font(.subheadline).foregroundStyle(ShaftTheme.muted)
      }
      HStack(spacing: 18) {
        if let likes = current.likeCount {
          Label(likes.formatted(), systemImage: "heart")
            .accessibilityLabel("喜欢 \(likes.formatted())")
        }
        if let comments = current.commentCount {
          Label(comments.formatted(), systemImage: "bubble.left")
            .accessibilityLabel("评论 \(comments.formatted())")
        }
      }
      .font(.footnote)
      .foregroundStyle(ShaftTheme.muted)
    }
  }

  @ViewBuilder private func contentView(_ content: FanboxContent) -> some View {
    switch content {
    case .text(let text, let heading):
      Text(text).font(heading ? .headline : .body).textSelection(.enabled)
    case .image(let preview, let original):
      Button {
        browser = BrowserPage(url: original)
      } label: {
        AsyncImage(url: preview) { phase in
          if let image = phase.image {
            image.resizable().scaledToFit()
          } else {
            Label("打开原图", systemImage: "photo").frame(minHeight: 48)
          }
        }
        .frame(maxWidth: .infinity)
      }
      .buttonStyle(.plain)
      .accessibilityLabel("打开原图")
    case .link(let title, let url):
      Link(destination: url) { Label(title, systemImage: "link").frame(minHeight: 48) }
    }
  }

  private func commentRow(_ comment: FanboxComment) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(comment.author ?? "FANBOX 用户").font(.subheadline.weight(.semibold))
      if let body = comment.body, !body.isEmpty { Text(body).textSelection(.enabled) }
      if let date = comment.createdDatetime, date.count >= 10 {
        Text(String(date.prefix(10))).font(.caption).foregroundStyle(ShaftTheme.muted)
      }
    }
  }

  private func load() async {
    guard !loading else { return }
    loading = true
    defer { loading = false }
    failure = nil
    commentsFailed = false
    do {
      let post = try await session.client.fanboxPost(id: self.post.id, access: access)
      try Task.checkCancellation()
      detail = post
    } catch {
      if !Task.isCancelled { failure = error.localizedDescription }
      return
    }
    do {
      let result = try await session.client.fanboxComments(for: current, access: access)
      try Task.checkCancellation()
      comments = result
    } catch {
      if !Task.isCancelled { commentsFailed = true }
    }
  }
}

private struct ComicCatalogView: View {
  @Environment(SessionStore.self) private var session
  @State private var catalog: ComicCatalog?
  @State private var error: String?
  @State private var retry = 0
  @State private var browser: BrowserPage?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        if session.user == nil {
          ShaftSignInPrompt(title: "登录后浏览 pixiv COMIC", icon: "book.closed")
        } else if let catalog {
          if !catalog.banners.isEmpty {
            ScrollView(.horizontal) {
              HStack(spacing: 12) {
                ForEach(catalog.banners) { banner in
                  if let url = banner.link {
                    Button {
                      browser = BrowserPage(url: url)
                    } label: {
                      ServiceCover(url: banner.image, height: 128)
                        .frame(width: 250)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("打开推荐漫画")
                  }
                }
              }
            }
            .scrollIndicators(.hidden)
          }
          if !catalog.works.isEmpty {
            Text("近期更新").font(ShaftTheme.title(21, relativeTo: .title2))
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 138), spacing: 12)], spacing: 12) {
              ForEach(catalog.works) { work in
                Button {
                  browser = BrowserPage(url: work.url)
                } label: {
                  VStack(alignment: .leading, spacing: 6) {
                    ServiceCover(url: work.image, height: 100)
                    Text(work.title ?? "pixiv COMIC").font(.headline).lineLimit(3)
                    if let author = work.author, !author.isEmpty {
                      Text(author).font(.caption).foregroundStyle(ShaftTheme.muted).lineLimit(2)
                    }
                  }
                  .frame(maxWidth: .infinity, alignment: .leading)
                  .padding(12)
                  .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 22))
                }
                .buttonStyle(.plain)
              }
            }
          } else if catalog.banners.isEmpty {
            ShaftStatus(title: "暂时没有可显示的漫画", icon: "book.closed")
          }
        } else if let error {
          ShaftStatus(title: "pixiv COMIC 加载失败", icon: "wifi.exclamationmark", message: error) {
            retry += 1
          }
        } else {
          ProgressView("加载漫画…").frame(maxWidth: .infinity, minHeight: 180)
        }
      }
      .padding(20)
      .frame(maxWidth: 720)
      .frame(maxWidth: .infinity)
    }
    .sheet(item: $browser) { item in
      ServiceBrowser(url: item.url) { browser = nil }.ignoresSafeArea()
    }
    .refreshable { await load() }
    .task(id: "\(session.revision.uuidString)-\(retry)") { await load() }
  }

  private func load() async {
    catalog = nil
    error = nil
    guard session.user != nil else { return }
    let revision = session.revision
    do {
      let result = try await session.request { access in
        guard let access else { throw PixivError.authenticationRequired }
        return try await session.client.comicCatalog(access: access)
      }
      try Task.checkCancellation()
      guard session.revision == revision else { return }
      catalog = result
    } catch {
      if !Task.isCancelled, session.revision == revision { self.error = error.localizedDescription }
    }
  }
}

private struct BrowserPage: Identifiable {
  let url: URL
  var id: URL { url }
}

private struct ServiceCover: View {
  let url: URL?
  let height: CGFloat

  var body: some View {
    ShaftTheme.placeholder
      .overlay {
        AsyncImage(url: url) { phase in
          if let image = phase.image {
            image.resizable().scaledToFill()
          } else {
            Image(systemName: "photo").foregroundStyle(ShaftTheme.muted)
          }
        }
      }
      .frame(height: height)
      .clipped()
      .clipShape(RoundedRectangle(cornerRadius: 12))
      .accessibilityHidden(true)
  }
}
