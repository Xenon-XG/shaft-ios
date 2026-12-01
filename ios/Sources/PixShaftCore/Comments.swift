import Foundation

public enum CommentWork: Hashable, Sendable {
  case illustration(Int64)
  case novel(Int64)

  var type: String {
    switch self {
    case .illustration: "illust"
    case .novel: "novel"
    }
  }

  var id: Int64 {
    switch self {
    case .illustration(let id), .novel(let id): id
    }
  }
}

public struct CommentQuery: Hashable, Sendable {
  public let work: CommentWork
  public let parent: Int64?

  public init(_ work: CommentWork, parent: Int64? = nil) {
    self.work = work
    self.parent = parent
  }
}

public struct WorkComment: Identifiable, Hashable, Sendable {
  public let id: Int64
  public let creator: Artist?
  public let body: String
  public let stamp: URL?
  public let timestamp: Date?
  public let hasReplies: Bool
}

struct AppCommentPage: Decodable {
  let comments: [AppComment]
  let next_url: URL?
}

struct AppComment: Decodable {
  struct Stamp: Decodable { let stamp_url: URL? }

  let id: Int64
  let user: AppArtist?
  let comment: String?
  let stamp: Stamp?
  let date: String?
  let has_replies: Bool?

  var displayed: WorkComment? {
    guard id > 0 else { return nil }
    let parsedDate = date.flatMap { try? Date.ISO8601FormatStyle().parse($0) }
    return WorkComment(
      id: id, creator: user?.artist, body: comment ?? "",
      stamp: stamp?.stamp_url?.pixivDisplayImage,
      timestamp: parsedDate, hasReplies: has_replies == true)
  }
}

extension PixivClient {
  public func comments(
    _ query: CommentQuery, cursor: PageCursor? = nil, access: PixivAccess? = nil
  ) async throws -> FeedBatch<WorkComment> {
    guard let access else { throw PixivError.authenticationRequired }
    guard query.work.id > 0, (query.parent ?? 1) > 0 else { throw PixivError.invalidURL }
    let type = query.work.type
    let url: URL
    if let parent = query.parent {
      url = try appPageURL(
        path: "/v2/\(type)/comment/replies",
        parameters: [("comment_id", String(parent))], cursor: cursor)
    } else {
      url = try appPageURL(
        path: "/v3/\(type)/comments",
        parameters: [("\(type)_id", String(query.work.id))], cursor: cursor)
    }
    let result: AppCommentPage = try await decode(fetch(request(url, access: access)))
    return FeedBatch(
      items: result.comments.compactMap(\.displayed),
      next: nextAppPage(result.next_url, after: url))
  }

  public func postComment(_ text: String, on query: CommentQuery, access: PixivAccess) async throws
  {
    let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard query.work.id > 0, (query.parent ?? 1) > 0, !body.isEmpty else {
      throw PixivError.invalidURL
    }
    let type = query.work.type
    let url = Self.url(Self.appHost, path: "/v1/\(type)/comment/add")
    var request = request(url, access: access)
    var form = [("\(type)_id", String(query.work.id)), ("comment", body)]
    if let parent = query.parent { form.append(("parent_comment_id", String(parent))) }
    Self.setForm(form, on: &request)
    _ = try await fetch(request)
  }

  public func removeComment(id: Int64, from work: CommentWork, access: PixivAccess) async throws {
    guard id > 0 else { throw PixivError.invalidURL }
    let url = Self.url(Self.appHost, path: "/v1/\(work.type)/comment/delete")
    var request = request(url, access: access)
    Self.setForm([("comment_id", String(id))], on: &request)
    _ = try await fetch(request)
  }
}
