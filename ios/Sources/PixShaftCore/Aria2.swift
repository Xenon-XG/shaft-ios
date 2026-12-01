import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public struct Aria2Job: Identifiable, Sendable {
  public let id: String
  let image: URL
  public let filename: String
}

extension ArtworkDownload {
  public func aria2Jobs(template: String) -> [Aria2Job] {
    let files = originals
    let names = DownloadArchive.names(for: self, files: files, template: template)
    return zip(files, names).enumerated().map { index, pair in
      Aria2Job(id: "\(id)-\(index)", image: pair.0, filename: pair.1)
    }
  }
}

public struct Aria2Client: Sendable {
  public let endpoint: URL
  private let client: PixivClient

  public init?(endpoint input: String, client: PixivClient = PixivClient()) {
    guard
      var components = URLComponents(string: input.trimmingCharacters(in: .whitespacesAndNewlines)),
      let scheme = components.scheme?.lowercased(), let host = components.host?.lowercased(),
      !host.isEmpty,
      scheme == "https" || (scheme == "http" && host.hasSuffix(".local")),
      components.user == nil, components.password == nil,
      components.query == nil, components.fragment == nil,
      (1...65_535).contains(components.port ?? (scheme == "https" ? 443 : 80))
    else { return nil }
    components.scheme = scheme
    if components.path.isEmpty || components.path == "/" { components.path = "/jsonrpc" }
    guard let endpoint = components.url else { return nil }
    self.endpoint = endpoint
    self.client = client
  }

  public func enqueue(
    _ job: Aria2Job, token: String = "", imageRoute: PixivImageRoute = .official
  ) async throws -> String {
    guard ArtworkDownload.supports(job.image) else { throw PixivError.invalidURL }
    let image = try imageRoute.destination(for: job.image)
    let body = AddURI(
      id: UUID().uuidString, params: .init(token: token, image: image, output: job.filename))
    var request = URLRequest(url: endpoint)
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    request.httpBody = try JSONEncoder().encode(body)
    let (data, response) = try await client.httpResponse(for: request)
    guard response.statusCode == 200 else { throw PixivError.http(response.statusCode) }
    let reply: Reply = try client.decode(data)
    guard reply.id == body.id else { throw PixivError.unexpectedResponse }
    if let error = reply.error { throw error }
    guard let result = reply.result, !result.isEmpty else { throw PixivError.unexpectedResponse }
    return result
  }

  private struct AddURI: Encodable {
    struct Parameters: Encodable {
      struct Options: Encodable {
        let out: String
        let header = ["Referer: https://www.pixiv.net/"]
      }

      let token: String
      let image: URL
      let output: String

      func encode(to encoder: Encoder) throws {
        var values = encoder.unkeyedContainer()
        if !token.isEmpty { try values.encode("token:" + token) }
        try values.encode([image.absoluteString])
        try values.encode(Options(out: output))
      }
    }
    let jsonrpc = "2.0"
    let method = "aria2.addUri"
    let id: String
    let params: Parameters
  }

  private struct Reply: Decodable {
    struct Failure: Decodable, LocalizedError {
      let code: Int
      let message: String

      var errorDescription: String? { "aria2（\(code)）\(message)" }
    }
    let id: String?
    let result: String?
    let error: Failure?
  }
}
