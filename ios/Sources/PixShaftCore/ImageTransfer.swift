import Foundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

struct ImageRepresentation: Codable, Equatable, Sendable {
  let validator: String
  let length: Int
  let origin: URL?
}

enum ImageTransfer: Sendable {
  static let chunkSize = 2 * 1024 * 1024
  static let maxBytes = 128 * 1024 * 1024

  case complete(Data)
  case partial(Data, ImageRepresentation)
  case restart
}

extension PixivClient {
  func originalImageBytes(
    at url: URL, offset: Int = 0, partial: ImageRepresentation? = nil,
    useRange: Bool = true, route: PixivImageRoute = .official, allowsCellularAccess: Bool = true
  ) async throws -> ImageTransfer {
    guard ArtworkDownload.supports(url) else { throw PixivError.invalidURL }
    let destination = try route.destination(for: url)
    var request = URLRequest(url: destination, cachePolicy: .reloadIgnoringLocalCacheData)
    request.allowsCellularAccess = allowsCellularAccess
    request.setValue("https://www.pixiv.net/", forHTTPHeaderField: "Referer")
    request.setValue("image/*", forHTTPHeaderField: "Accept")
    request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
    if useRange {
      let end = offset + ImageTransfer.chunkSize - 1
      request.setValue("bytes=\(offset)-\(end)", forHTTPHeaderField: "Range")
      if let partial {
        request.setValue(partial.validator, forHTTPHeaderField: "If-Range")
      }
    }

    let (data, response) = try await httpResponse(for: request)
    guard data.count <= ImageTransfer.maxBytes else { throw ArtworkDownloadError.imageTooLarge }

    switch response.statusCode {
    case 200:
      return .complete(data)
    case 206 where useRange:
      if let encoding = response.value(forHTTPHeaderField: "Content-Encoding"),
        encoding.lowercased() != "identity"
      {
        return .restart
      }
      guard let range = response.value(forHTTPHeaderField: "Content-Range"),
        let length = representationLength(for: range, offset: offset, count: data.count),
        data.count <= ImageTransfer.chunkSize
      else { throw PixivError.unexpectedResponse }
      guard length <= ImageTransfer.maxBytes else { throw ArtworkDownloadError.imageTooLarge }

      let validator = imageValidator(response)
      if let partial {
        guard partial.length == length, validator == nil || partial.validator == validator
        else { return .restart }
        return .partial(data, partial)
      }
      if offset == 0, data.count == length { return .complete(data) }
      guard let validator else { return .restart }
      return .partial(
        data, ImageRepresentation(validator: validator, length: length, origin: destination))
    case 416 where useRange:
      return .restart
    case 403:
      throw PixivError.forbidden
    default:
      throw PixivError.http(response.statusCode)
    }
  }

  private func representationLength(for range: String, offset: Int, count: Int) -> Int? {
    guard count > 0, range.hasPrefix("bytes ") else { return nil }
    let extent = range.dropFirst(6).split(separator: "/", omittingEmptySubsequences: false)
    guard extent.count == 2, let total = Int(extent[1]) else { return nil }
    let positions = extent[0].split(separator: "-", omittingEmptySubsequences: false)
    guard positions.count == 2, let first = Int(positions[0]), let last = Int(positions[1]),
      first == offset, last == offset + count - 1, total > last
    else { return nil }
    return total
  }

  private func imageValidator(_ response: HTTPURLResponse) -> String? {
    if let etag = response.value(forHTTPHeaderField: "ETag"),
      etag.count > 2, etag.hasPrefix("\""), etag.hasSuffix("\"")
    {
      return etag
    }
    return response.value(forHTTPHeaderField: "Last-Modified")
  }
}
