import PixShaftCore
import SwiftUI

struct NotificationsView: View {
  @Environment(SessionStore.self) private var session
  @State private var showingAnnouncements = false

  var body: some View {
    VStack(spacing: 0) {
      if session.user != nil {
        Picker("通知类别", selection: $showingAnnouncements) {
          Text("通知").tag(false)
          Text("公告").tag(true)
        }
        .pickerStyle(.segmented)
        .frame(minHeight: 48)
        .frame(maxWidth: 720)
        .padding(.horizontal, 20)
        if showingAnnouncements { AnnouncementList() } else { NoticeFeedView(feed: NoticeFeed()) }
      } else {
        ShaftSignInPrompt(title: "登录后查看通知", icon: "bell")
          .frame(maxHeight: .infinity)
      }
    }
    .background(ShaftTheme.background)
    .navigationTitle("通知与公告")
  }
}

private struct NoticeFeedView: View {
  @Environment(SessionStore.self) private var session
  let feed: NoticeFeed

  var body: some View {
    PagedFeedView(feed: feed, emptyMessage: "暂无通知。", loadPage: session.client.notifications) {
      notices in
      LazyVStack(spacing: 12) {
        ForEach(notices) { notice in
          VStack(alignment: .leading, spacing: 8) {
            if let link = notice.link {
              NavigationLink(value: link) { card(notice) }
                .buttonStyle(.plain)
            } else if let website = notice.website {
              Link(destination: website) { card(notice) }
                .buttonStyle(.plain)
            } else {
              card(notice)
            }
            if let groupTitle = notice.groupTitle, feed.groupID == nil {
              NavigationLink {
                NoticeFeedView(feed: NoticeFeed(groupID: notice.id))
                  .navigationTitle(groupTitle)
              } label: {
                Label(groupTitle, systemImage: "chevron.forward")
                  .frame(minHeight: 44)
              }
            }
          }
          .padding(12)
          .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 20))
        }
      }
    }
  }

  private func card(_ notice: PixivNotice) -> some View {
    HStack(spacing: 10) {
      if let icon = notice.icon {
        PixivImage(url: icon, maxPixels: 108, label: "", contentMode: .fill)
          .frame(width: 40, height: 40)
          .clipShape(Circle())
          .accessibilityHidden(true)
      }
      VStack(alignment: .leading, spacing: 5) {
        Text(notice.text.plainPixivCaption).font(.subheadline)
        if let date = notice.date {
          Text(date).font(.caption).foregroundStyle(ShaftTheme.muted)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      if let thumbnail = notice.thumbnail {
        PixivImage(url: thumbnail, maxPixels: 138, label: "", contentMode: .fill)
          .frame(width: 50, height: 50)
          .clipShape(RoundedRectangle(cornerRadius: 9))
          .accessibilityHidden(true)
      }
      if !notice.isRead || notice.groupHasUnread {
        Image(systemName: "circle.fill")
          .font(.system(size: 7))
          .foregroundStyle(.tint)
          .accessibilityLabel("未读")
      }
    }
    .frame(minHeight: 48)
    .contentShape(Rectangle())
  }
}

private struct AnnouncementList: View {
  @Environment(SessionStore.self) private var session
  @State private var items: [AnnouncementCategory] = []
  @State private var error: String?
  @State private var loading = true
  @State private var retry = 0

  private struct LoadKey: Hashable {
    let session: UUID
    let retry: Int
  }

  var body: some View {
    List {
      if loading && items.isEmpty {
        ProgressView("加载公告…")
      } else if let error {
        ShaftStatus(title: "无法加载公告", icon: "exclamationmark.bubble", message: error) {
          retry &+= 1
        }
      } else if items.isEmpty {
        ContentUnavailableView("暂无公告", systemImage: "bell")
      }
      ForEach(items) { category in
        Section(category.title) {
          ForEach(category.announcements) { item in AnnouncementLink(item: item) }
          NavigationLink("更多公告") {
            PagedFeedView(
              feed: category.id, emptyMessage: "暂无公告。", loadPage: session.client.announcements
            ) { items in
              LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(items) { item in AnnouncementLink(item: item) }
              }
            }
            .navigationTitle(category.title)
          }
        }
      }
    }
    .task(id: LoadKey(session: session.revision, retry: retry)) { await load() }
    .refreshable { await load() }
  }

  private func load() async {
    loading = true
    error = nil
    defer { if !Task.isCancelled { loading = false } }
    do {
      let latest = try await session.request { access in
        guard let access else { throw PixivError.authenticationRequired }
        return try await session.client.announcementCategories(access: access)
      }
      try Task.checkCancellation()
      items = latest
    } catch {
      if !Task.isCancelled { self.error = error.localizedDescription }
    }
  }
}

private struct AnnouncementLink: View {
  let item: PixivAnnouncement

  var body: some View {
    Link(destination: item.website) {
      VStack(alignment: .leading, spacing: 5) {
        Text(item.title.plainPixivCaption).font(.subheadline)
        if let date = item.date { Text(date).font(.caption).foregroundStyle(ShaftTheme.muted) }
      }
      .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
    }
  }
}

struct PixivLinkScreen: View {
  let link: PixivWorkLink

  var body: some View {
    switch link {
    case .artwork(let id): ArtworkDetailView(id: id, initial: nil)
    case .novel(let id): NovelDetailView(id: id, initial: nil)
    case .artist(let id): ArtistProfileView(route: ArtistRoute(id: id))
    }
  }
}
