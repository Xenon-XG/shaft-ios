import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

@Test func pixivLinksRecognizeWorkTargetsAndIgnoreTheOAuthCallback() throws {
  let artwork = try #require(URL(string: "pixshaft://illusts/1234"))
  let novel = try #require(URL(string: "pixiv://novels/2345"))
  let artist = try #require(URL(string: "https://www.pixiv.net/en/users/3456"))
  let callback = try #require(URL(string: "pixiv://account/login?code=example-code"))
  let unrelated = try #require(URL(string: "https://pixiv.net.example.test/artworks/1234"))
  #expect(PixivWorkLink(url: artwork) == .artwork(1234))
  #expect(PixivWorkLink(url: novel) == .novel(2345))
  #expect(PixivWorkLink(url: artist) == .artist(3456))
  #expect(PixivWorkLink(url: callback) == nil)
  #expect(PixivWorkLink(url: unrelated) == nil)
}

@Test func pixivInboxLoadsGroupedNoticesAndAnnouncementCategories() async throws {
  let client = PixivClient { request in
    let url = try #require(request.url)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fake-token")
    let body: String
    switch url.path {
    case "/v1/notification/list":
      body = #"""
        {"notifications":[{"id":90,"content":{"text":"<b>Artist</b> followed you"},
         "view_more":{"title":"New followers","unread_exists":true},"target_url":"pixiv://users/42","is_read":false}],
         "next_url":"https://app-api.pixiv.net/v1/notification/list?offset=30"}
        """#
    case "/v1/notification/view-more":
      #expect(url.query == "notification_id=90")
      body =
        #"{"notifications":[{"id":91,"content":{"text":"An illustration"},"target_url":"pixiv://illusts/23"}]}"#
    case "/v1/info/latest":
      body = #"""
        {"categorized_infos":[{"category_id":50,"category_title":"Updates","info_list":[
        {"id":55,"title":"Announcement","url":"https://www.pixiv.net/info.php?id=55"},
        {"id":56,"title":"Bad link","url":"javascript:alert(1)"}]}]}
        """#
    case "/v1/info/list":
      #expect(url.query == "cid=50")
      body =
        #"{"categorized_info":{"category_id":50,"info_list":[{"id":57,"title":"Next","url":"https://www.pixiv.net/info.php?id=57"}]}}"#
    default: throw URLError(.unsupportedURL)
    }
    let response = try #require(
      HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
    return (Data(body.utf8), response)
  }
  let access = PixivAccess(token: "fake-token", clientTime: "time", clientHash: "hash")
  let inbox = try await client.notifications(NoticeFeed(), access: access)
  #expect(inbox.items.first?.link == .artist(42))
  #expect(inbox.items.first?.groupHasUnread == true)
  #expect(inbox.next != nil)
  let group = try await client.notifications(NoticeFeed(groupID: 90), access: access)
  #expect(group.items.first?.link == .artwork(23))
  let categories = try await client.announcementCategories(access: access)
  #expect(categories.first?.announcements.map(\.id) == [55])
  let recent = try await client.announcements(50, access: access)
  #expect(recent.items.map(\.id) == [57])
}
