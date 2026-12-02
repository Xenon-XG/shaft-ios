import Foundation
import ZIPFoundation

#if canImport(CryptoKit)
  import CryptoKit
#endif
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

public enum ShaftStickerCategory: String, CaseIterable, Identifiable, Sendable {
  case customized, `static`, animation
  public var id: Self { self }
}

public struct ShaftSticker: Identifiable, Sendable {
  public let id: Int64
  public let name: String
  public let category: ShaftStickerCategory
  fileprivate let imagePath: String
  fileprivate let package: StickerPackage
}

public actor ShaftStickers {
  public static let shared = ShaftStickers()
  private static let metadataHost = "api.pixshaft.com"
  private static let cdnHost = "release-assets.githubusercontent.com"
  private static let maxArchiveSize = 128 * 1_024 * 1_024
  private static let maxStickerSize = 2 * 1_024 * 1_024
  private static let downloads: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpShouldSetCookies = false
    configuration.httpCookieStorage = nil
    configuration.urlCredentialStorage = nil
    configuration.timeoutIntervalForResource = 180
    return URLSession(configuration: configuration, delegate: StickerRedirects(), delegateQueue: nil)
  }()

  private let transport: PixivClient
  private var catalogs: [ShaftStickerCategory: [ShaftSticker]] = [:]
  private var catalogLoads: [ShaftStickerCategory: Task<[ShaftSticker], Error>] = [:]
  private var archives: [String: Archive] = [:]
  private var archiveLoads: [String: Task<URL, Error>] = [:]

  public init(transport: PixivClient = PixivClient()) { self.transport = transport }

  public func stickers(in category: ShaftStickerCategory) async throws -> [ShaftSticker] {
    if let cached = catalogs[category] { return cached }
    if let task = catalogLoads[category] { return try await task.value }
    let transport = self.transport
    let task = Task { try await Self.loadCatalog(category, transport: transport) }
    catalogLoads[category] = task
    defer { catalogLoads[category] = nil }
    let result = try await task.value
    catalogs[category] = result
    return result
  }

  public func sticker(_ id: Int64) async throws -> ShaftSticker? {
    var failure: Error?
    for type in [ShaftStickerCategory.static, .customized, .animation] {
      do {
        if let found = try await stickers(in: type).first(where: { $0.id == id }) { return found }
      } catch { failure = error }
    }
    if let failure { throw failure }
    return nil
  }

  public func preview(_ sticker: ShaftSticker) async throws -> Data {
    let archive = try await archive(sticker.package)
    try Task.checkCancellation()
    guard let entry = archive[sticker.imagePath], entry.type == .file,
      (1...UInt64(Self.maxStickerSize)).contains(entry.uncompressedSize)
    else { throw ShaftPlaza.Failure.incompatibleResponse }
    var result = Data()
    _ = try archive.extract(entry) { chunk in
      guard result.count + chunk.count <= Self.maxStickerSize else { throw ShaftPlaza.Failure.incompatibleResponse }
      result.append(chunk)
    }
    guard result.count == Int(entry.uncompressedSize) else { throw ShaftPlaza.Failure.incompatibleResponse }
    return result
  }

  private static func loadCatalog(_ type: ShaftStickerCategory, transport: PixivClient) async throws -> [ShaftSticker] {
    guard let url = URL(string: "https://\(metadataHost)/f/v1/stickers?type=\(type.rawValue)")
    else { throw ShaftPlaza.Failure.invalidRequest }
    var request = URLRequest(url: url)
    request.httpShouldHandleCookies = false
    request.setValue("application/json", forHTTPHeaderField: "Accept")
    let (data, response) = try await transport.httpResponse(for: request)
    guard response.url == url, data.count <= 8 * 1_024 * 1_024 else { throw ShaftPlaza.Failure.incompatibleResponse }
    try ShaftServiceSession.checkStatus(response)
    let catalog = try ShaftServiceSession.decode(StickerManifest.self, from: data)
    let directory = type == .animation ? "sticker/animation/64" : "emoji/64"
    guard let package = catalog.pkgList.first(where: { $0.width == 64 && $0.path == directory }),
      (1...maxArchiveSize).contains(package.size), package.sha256.utf8.count == 64,
      package.sha256.allSatisfy({ "0123456789abcdef".contains($0) })
    else { throw ShaftPlaza.Failure.incompatibleResponse }
    var seen: Set<Int64> = []
    let records = (catalog.groupList ?? []).flatMap(\.stickerList) + (catalog.stickerList ?? [])
    return records.compactMap { item in
      guard item.stickerId > 0, !item.name.isEmpty,
        let resource = item.media.resourceList.first(where: { $0.width == 64 }),
        let url = URL(string: resource.url), url.isSecure(on: "fbase.fivedegrees.ai"),
        url.query == nil, url.fragment == nil,
        url.path.hasPrefix("/" + directory + "/"),
        url.pathComponents.allSatisfy({ $0 != ".." && $0 != "." }),
        ["png", "webp", "gif"].contains(url.pathExtension.lowercased()), seen.insert(item.stickerId).inserted
      else { return nil }
      return ShaftSticker(
        id: item.stickerId, name: item.name, category: type,
        imagePath: String(url.path.dropFirst()), package: package)
    }
  }

  private func archive(_ package: StickerPackage) async throws -> Archive {
    let digest = package.sha256
    if let existing = archives[digest] { return existing }
    let task: Task<URL, Error>
    if let loading = archiveLoads[digest] {
      task = loading
    } else {
      task = Task { try await Self.downloadArchive(package) }
      archiveLoads[digest] = task
    }
    defer { archiveLoads[digest] = nil }
    let file = try await task.value
    if let existing = archives[digest] { return existing }
    let archive = try Archive(url: file, accessMode: .read)
    archives[digest] = archive
    return archive
  }

  private static func downloadArchive(_ package: StickerPackage) async throws -> URL {
    #if canImport(CryptoKit)
      let root = URL.cachesDirectory.appending(path: "PixShaft/Stickers")
      try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
      let file = root.appending(path: package.sha256 + ".zip")
      if try verified(file, package: package) { return file }
      guard let url = URL(string:
        "https://github.com/CeuiLiSA/Pixiv-Shaft/releases/download/sticker-assets/\(package.sha256).zip")
      else { throw ShaftPlaza.Failure.invalidRequest }
      var request = URLRequest(url: url)
      request.httpShouldHandleCookies = false
      let (temporary, response) = try await downloads.download(for: request)
      defer { try? FileManager.default.removeItem(at: temporary) }
      guard let response = response as? HTTPURLResponse,
        response.url == url || response.url?.isSecure(on: cdnHost) == true
      else { throw ShaftPlaza.Failure.incompatibleResponse }
      try ShaftServiceSession.checkStatus(response)
      guard try verified(temporary, package: package) else { throw ShaftPlaza.Failure.incompatibleResponse }
      if FileManager.default.fileExists(atPath: file.path) {
        _ = try FileManager.default.replaceItemAt(file, withItemAt: temporary)
      } else {
        try FileManager.default.moveItem(at: temporary, to: file)
      }
      return file
    #else
      throw ShaftPlaza.Failure.incompatibleResponse
    #endif
  }

  #if canImport(CryptoKit)
    private static func verified(_ file: URL, package: StickerPackage) throws -> Bool {
      guard let length = try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize,
        length == package.size else { return false }
      let handle = try FileHandle(forReadingFrom: file)
      defer { try? handle.close() }
      var hash = SHA256()
      while let chunk = try handle.read(upToCount: 256 * 1_024), !chunk.isEmpty {
        try Task.checkCancellation()
        hash.update(data: chunk)
      }
      return hash.finalize().map { String(format: "%02x", $0) }.joined() == package.sha256
    }
  #endif

  private final class StickerRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(
      _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
      newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
      completionHandler(request.url?.isSecure(on: cdnHost) == true ? request : nil)
    }
  }
}

private struct StickerPackage: Decodable, Sendable {
  let width: Int
  let path: String
  let size: Int
  let sha256: String
}

private struct StickerManifest: Decodable {
  struct Group: Decodable {
    let stickerList: [Record]
  }

  struct Record: Decodable {
    struct Media: Decodable {
      struct Resource: Decodable {
        let width: Int
        let url: String
      }

      let resourceList: [Resource]
    }

    let stickerId: Int64
    let name: String
    let media: Media
  }

  let pkgList: [StickerPackage]
  let groupList: [Group]?
  let stickerList: [Record]?
}
