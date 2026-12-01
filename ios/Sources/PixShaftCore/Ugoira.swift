import Foundation
import ZIPFoundation

#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public enum UgoiraError: LocalizedError, Equatable {
  case invalidMetadata
  case invalidArchive
  case tooLarge

  public var errorDescription: String? {
    switch self {
    case .invalidMetadata: "Pixiv 返回的动图帧信息不完整。"
    case .invalidArchive: "动图压缩包损坏或缺少帧。"
    case .tooLarge: "动图超过当前播放器的大小限制。"
    }
  }
}

public struct UgoiraFrame: Sendable {
  public let name: String
  public let duration: TimeInterval
  public let data: Data
}

public struct UgoiraAnimation: Sendable {
  public let frames: [UgoiraFrame]
  private let playheads: [TimeInterval]
  public let duration: TimeInterval

  init(frames: [UgoiraFrame]) {
    self.frames = frames
    var elapsed: TimeInterval = 0
    playheads = frames.map { frame in
      defer { elapsed += frame.duration }
      return elapsed
    }
    duration = elapsed
  }

  public func startTime(for index: Int) -> TimeInterval {
    playheads.indices.contains(index) ? playheads[index] : 0
  }

  public func frameIndex(at time: TimeInterval) -> Int {
    guard time.isFinite, duration > 0 else { return 0 }
    let position = max(0, time).truncatingRemainder(dividingBy: duration)
    var lower = 0
    var upper = playheads.count
    while lower + 1 < upper {
      let middle = lower + (upper - lower) / 2
      if playheads[middle] <= position { lower = middle } else { upper = middle }
    }
    return lower
  }
}

struct UgoiraFrameDescriptor: Decodable, Sendable {
  let file: String
  let delay: Int
}

struct AppUgoira: Decodable {
  struct Metadata: Decodable {
    struct ZipURLs: Decodable { let medium: URL }
    let zip_urls: ZipURLs
    let frames: [UgoiraFrameDescriptor]
  }

  let ugoira_metadata: Metadata
}

struct WebUgoira: Decodable {
  let src: URL
  let frames: [UgoiraFrameDescriptor]
}

enum UgoiraArchive {
  private static let maxZipBytes = 100 * 1024 * 1024
  private static let maxFrameBytes = 10 * 1024 * 1024
  private static let maxImageBytes = 160 * 1024 * 1024

  static func validate(_ descriptors: [UgoiraFrameDescriptor]) throws {
    guard !descriptors.isEmpty, descriptors.count <= 2000,
      Set(descriptors.map(\.file)).count == descriptors.count,
      descriptors.allSatisfy({ descriptor in
        (1...120_000).contains(descriptor.delay)
          && descriptor.file.range(
            of: #"^[0-9]{1,12}\.(jpg|jpeg|png|webp)$"#,
            options: [.regularExpression, .caseInsensitive]) != nil
      })
    else { throw UgoiraError.invalidMetadata }
  }

  static func read(_ data: Data, descriptors: [UgoiraFrameDescriptor]) throws -> UgoiraAnimation {
    guard data.count <= maxZipBytes else { throw UgoiraError.tooLarge }
    guard let archive = try? Archive(data: data, accessMode: .read, pathEncoding: nil) else {
      throw UgoiraError.invalidArchive
    }
    let expected = Set(descriptors.map(\.file))
    var entries: [String: Entry] = [:]
    for entry in archive where expected.contains(entry.path) {
      guard entries[entry.path] == nil, entry.type == .file else {
        throw UgoiraError.invalidArchive
      }
      entries[entry.path] = entry
    }

    var remaining = maxImageBytes
    let frames = try descriptors.map { descriptor in
      try Task.checkCancellation()
      guard let entry = entries[descriptor.file] else { throw UgoiraError.invalidArchive }
      let limit = min(maxFrameBytes, remaining)
      guard entry.uncompressedSize <= UInt64(limit) else { throw UgoiraError.tooLarge }
      var pixels = Data()
      do {
        let checksum = try archive.extract(entry) { bytes in
          try Task.checkCancellation()
          guard bytes.count <= limit - pixels.count else { throw UgoiraError.tooLarge }
          pixels.append(bytes)
        }
        guard checksum == entry.checksum, UInt64(pixels.count) == entry.uncompressedSize,
          !pixels.isEmpty
        else { throw UgoiraError.invalidArchive }
      } catch let error as UgoiraError {
        throw error
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        throw UgoiraError.invalidArchive
      }
      remaining -= pixels.count
      return UgoiraFrame(
        name: descriptor.file, duration: Double(descriptor.delay) / 1000, data: pixels)
    }
    return UgoiraAnimation(frames: frames)
  }
}

extension PixivClient {
  public func animation(
    for artwork: Artwork, access: PixivAccess? = nil, route: PixivImageRoute = .official
  ) async throws -> UgoiraAnimation {
    guard artwork.id > 0, artwork.kind == .animation else { throw PixivError.unavailable }
    let archiveURL: URL
    let descriptors: [UgoiraFrameDescriptor]
    if let access {
      let url = Self.url(
        Self.appHost, path: "/v1/ugoira/metadata",
        parameters: [("illust_id", String(artwork.id))])
      let result: AppUgoira = try await decode(fetch(request(url, access: access)))
      archiveURL = result.ugoira_metadata.zip_urls.medium
      descriptors = result.ugoira_metadata.frames
    } else {
      let result: WebUgoira = try await webBody(
        "/ajax/illust/\(artwork.id)/ugoira_meta",
        parameters: [("lang", "zh")])
      archiveURL = result.src
      descriptors = result.frames
    }
    try UgoiraArchive.validate(descriptors)
    guard archiveURL.pixivImage != nil, archiveURL.pathExtension.lowercased() == "zip" else {
      throw PixivError.invalidURL
    }
    var download = URLRequest(url: try route.destination(for: archiveURL))
    download.setValue("https://www.pixiv.net/", forHTTPHeaderField: "Referer")
    download.setValue("application/zip", forHTTPHeaderField: "Accept")
    let data = try await fetch(download)
    let extractor = Task.detached(priority: .userInitiated) {
      try UgoiraArchive.read(data, descriptors: descriptors)
    }
    return try await withTaskCancellationHandler {
      try await extractor.value
    } onCancel: {
      extractor.cancel()
    }
  }
}
