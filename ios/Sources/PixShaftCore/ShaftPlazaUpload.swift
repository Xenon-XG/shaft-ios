import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public struct ShaftPlazaUpload: Equatable, Sendable {
  public static let maxBytes = 30 * 1_024 * 1_024
  public static let contentTypes: Set<String> = ["image/jpeg", "image/png", "image/webp", "image/gif"]

  public let file: URL
  public let contentType: String
  public let size: Int
  public let width: Int
  public let height: Int

  public init?(file: URL, contentType: String, size: Int, width: Int, height: Int) {
    guard file.isFileURL, Self.contentTypes.contains(contentType), (1...Self.maxBytes).contains(size),
      width > 0, height > 0 else { return nil }
    self.file = file
    self.contentType = contentType
    self.size = size
    self.width = width
    self.height = height
  }
}

public struct ShaftPlazaUploadTicket: Sendable {
  fileprivate let mediaID: String
  fileprivate let objectKey: String
  fileprivate let uploadURL: URL
  fileprivate let headers: [String: String]
  fileprivate let expiresAt: Int64
  fileprivate let source: ShaftPlazaUpload
  fileprivate let account: Int64
  fileprivate let endpoint: URL
}

public struct ShaftPlazaMedia: Sendable {
  public let id: String
  fileprivate let account: Int64
  fileprivate let endpoint: URL
}

extension ShaftPlaza {
  typealias StorageUpload = @Sendable (URLRequest, URL) async throws -> (Data, URLResponse)

  private static let storageSession: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpShouldSetCookies = false
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.timeoutIntervalForResource = 180
    return URLSession(configuration: configuration, delegate: RejectRedirects(), delegateQueue: nil)
  }()

  public func upload(
    _ source: ShaftPlazaUpload, resuming ticket: ShaftPlazaUploadTicket? = nil,
    remember: @Sendable (ShaftPlazaUploadTicket) async throws -> Void
  ) async throws -> ShaftPlazaMedia {
    try await upload(source, resuming: ticket, put: { request, file in
      try await Self.storageSession.upload(for: request, fromFile: file)
    }, remember: remember)
  }

  func upload(
    _ source: ShaftPlazaUpload, resuming ticket: ShaftPlazaUploadTicket? = nil,
    put: StorageUpload, remember: @Sendable (ShaftPlazaUploadTicket) async throws -> Void
  ) async throws -> ShaftPlazaMedia {
    if let ticket {
      guard ticket.source == source, ticket.account == session.accountID, ticket.endpoint == endpoint
      else { throw Failure.invalidRequest }
      switch try await complete(ticket) {
      case .ready(let media): return media
      case .missing where ticket.remainingSeconds >= 60:
        return try await store(ticket, put: put)
      case .missing, .expired: break
      }
    }

    let input = UploadInit(contentType: source.contentType, size: source.size)
    let data = try await session.request("POST", path: "/v1/media/upload/init", body: JSONEncoder().encode(input))
    let wire = try ShaftServiceSession.decode(UploadGrant.self, from: data)
    guard wire.method == "PUT", Self.validMediaID(wire.mediaId),
      wire.objectKey.hasPrefix("users/\(session.accountID)/"), wire.objectKey.utf8.count <= 1_024,
      let url = URL(string: wire.uploadUrl), url.scheme?.lowercased() == "https",
      let host = url.host, !host.isEmpty, url.port == nil || url.port == 443,
      url.user == nil, url.password == nil, url.fragment == nil
    else { throw Failure.incompatibleResponse }
    let ticket = ShaftPlazaUploadTicket(
      mediaID: wire.mediaId, objectKey: wire.objectKey, uploadURL: url, headers: wire.headers ?? [:],
      expiresAt: wire.expiresAt, source: source, account: session.accountID, endpoint: endpoint)
    _ = try storageRequest(for: ticket)
    try await remember(ticket)
    return try await store(ticket, put: put)
  }

  func mediaIDs(_ items: [ShaftPlazaMedia], limit: Int) throws -> [String] {
    let ids = items.map(\.id)
    guard ids.count <= limit, Set(ids).count == ids.count,
      items.allSatisfy({ $0.account == session.accountID && $0.endpoint == endpoint })
    else { throw Failure.invalidRequest }
    return ids
  }

  private func store(
    _ ticket: ShaftPlazaUploadTicket, put: StorageUpload
  ) async throws -> ShaftPlazaMedia {
    let request = try storageRequest(for: ticket)
    let file = ticket.source.file
    let attributes = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard attributes.isRegularFile == true, attributes.fileSize == ticket.source.size
    else { throw Failure.invalidRequest }
    try await session.checkOpen()
    let (_, reply) = try await put(request, file)
    guard let response = reply as? HTTPURLResponse, response.url == request.url
    else { throw Failure.incompatibleResponse }
    try ShaftServiceSession.checkStatus(response)
    switch try await complete(ticket) {
    case .ready(let media): return media
    case .missing, .expired: throw Failure.http(409)
    }
  }

  private func storageRequest(for ticket: ShaftPlazaUploadTicket) throws -> URLRequest {
    guard ticket.remainingSeconds > 0, ticket.headers.count <= 16 else { throw Failure.incompatibleResponse }
    var request = URLRequest(url: ticket.uploadURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
    request.httpMethod = "PUT"
    request.httpShouldHandleCookies = false
    request.setValue(ticket.source.contentType, forHTTPHeaderField: "Content-Type")
    request.setValue(String(ticket.source.size), forHTTPHeaderField: "Content-Length")
    let allowedName = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-")
    var seen: Set<String> = []
    for (key, value) in ticket.headers {
      let name = key.lowercased()
      guard value.utf8.count <= 2_048, value.rangeOfCharacter(from: .controlCharacters) == nil,
        name.rangeOfCharacter(from: allowedName.inverted) == nil, seen.insert(name).inserted
      else { throw Failure.incompatibleResponse }
      switch name {
      case "content-type":
        guard value.lowercased() == ticket.source.contentType else { throw Failure.incompatibleResponse }
      case "content-length":
        guard value == String(ticket.source.size) else { throw Failure.incompatibleResponse }
      case "content-md5": break
      default:
        guard name.hasPrefix("x-cos-") else { throw Failure.incompatibleResponse }
      }
      request.setValue(value, forHTTPHeaderField: name)
    }
    return request
  }

  private func complete(_ ticket: ShaftPlazaUploadTicket) async throws -> Completion {
    let source = ticket.source
    let body = try JSONEncoder().encode(UploadComplete(
      mediaId: ticket.mediaID, objectKey: ticket.objectKey,
      contentType: source.contentType, size: source.size, width: source.width, height: source.height))
    let (data, response) = try await session.response("POST", path: "/v1/media/upload/complete", body: body)
    switch response.statusCode {
    case 404: return .expired
    case 409:
      let reason = try? JSONDecoder().decode(UploadRejection.self, from: data)
      return reason?.error == "media_not_uploaded" ? .missing : .expired
    default: try ShaftServiceSession.checkStatus(response)
    }
    let result = try ShaftServiceSession.decode(UploadResult.self, from: data)
    guard result.mediaId == ticket.mediaID, result.objectKey == ticket.objectKey,
      result.contentType == source.contentType, result.size == source.size,
      result.width == source.width, result.height == source.height
    else { throw Failure.incompatibleResponse }
    return .ready(ShaftPlazaMedia(id: result.mediaId, account: session.accountID, endpoint: endpoint))
  }

  private static func validMediaID(_ value: String) -> Bool {
    !value.isEmpty && value.utf8.count <= 256 && value.rangeOfCharacter(from: .controlCharacters) == nil
  }

  private enum Completion {
    case ready(ShaftPlazaMedia)
    case missing
    case expired
  }

  private struct UploadInit: Encodable {
    let scene = "plaza"
    let contentType: String
    let size: Int
  }

  private struct UploadGrant: Decodable {
    let mediaId: String
    let objectKey: String
    let method: String
    let uploadUrl: String
    let expiresAt: Int64
    let headers: [String: String]?
  }

  private struct UploadComplete: Encodable {
    let mediaId: String
    let objectKey: String
    let contentType: String
    let size: Int
    let width: Int
    let height: Int
  }

  private struct UploadResult: Decodable {
    let mediaId: String
    let objectKey: String
    let contentType: String
    let size: Int
    let width: Int?
    let height: Int?
  }

  private struct UploadRejection: Decodable {
    let error: String
  }
}

extension ShaftPlazaUploadTicket {
  fileprivate var remainingSeconds: TimeInterval {
    Double(expiresAt) / 1_000 - Date.now.timeIntervalSince1970
  }
}
