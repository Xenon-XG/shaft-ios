import Foundation
import ZIPFoundation

public enum ArtworkDownloadError: LocalizedError, Equatable {
  case originalsUnavailable
  case invalidImage
  case imageTooLarge
  case incomplete

  public var errorDescription: String? {
    switch self {
    case .originalsUnavailable: "作品的部分原图不可用。请重新加载详情后再试。"
    case .invalidImage: "图片服务器返回了无法识别的原图。"
    case .imageTooLarge: "这张原图超过了 128 MB 的下载限制。"
    case .incomplete: "这项下载还没有完成。"
    }
  }
}

public struct ArtworkDownload: Codable, Identifiable, Sendable {
  public enum Status: String, Codable, Sendable {
    case queued, downloading, paused, failed, complete
  }

  public let id: Int64
  public let title: String
  public let creator: String
  public let caption: String?
  public let originals: [URL]
  public fileprivate(set) var status: Status
  public fileprivate(set) var completedPages: Int
  public fileprivate(set) var failure: String?

  public var pageCount: Int { originals.count }
  public func pages(supplementing known: [ArtworkPage], expectedCount: Int) -> [ArtworkPage] {
    guard expectedCount == originals.count, known.count < expectedCount else { return known }
    let remaining = originals.dropFirst(known.count).map {
      ArtworkPage(image: $0, original: $0, width: nil, height: nil)
    }
    return known + remaining
  }

  public init(artwork: Artwork, pages: [ArtworkPage]) throws {
    let originals = pages.compactMap(\.original)
    guard artwork.id > 0, !originals.isEmpty, originals.count == pages.count,
      originals.count == artwork.pageCount, originals.allSatisfy(Self.supports)
    else { throw ArtworkDownloadError.originalsUnavailable }
    id = artwork.id
    title = artwork.title
    creator = artwork.creator
    caption = artwork.caption
    self.originals = originals
    status = .queued
    completedPages = 0
  }

  static func supports(_ url: URL) -> Bool {
    url.pixivImage != nil
      && ["jpg", "jpeg", "png", "webp", "gif", "avif"].contains(
        url.pathExtension.lowercased())
  }
}

public struct ArtworkDownloadPage: Sendable {
  public let index: Int
  public let source: URL
}

public actor ArtworkDownloadLedger {
  private let root: URL
  private var records: [ArtworkDownload] = []
  private var opened = false
  private var transfers = Set<Int64>()

  public init(directory: URL) {
    root = directory
  }

  public func downloads() throws -> [ArtworkDownload] {
    try open()
    return records
  }

  public func add(_ download: ArtworkDownload) throws {
    try open()
    guard !records.contains(where: { $0.id == download.id }) else { return }
    try persist(records + [download])
  }

  public func claimNext() throws -> ArtworkDownload? {
    try open()
    guard !records.contains(where: { $0.status == .downloading }),
      let index = records.firstIndex(where: { $0.status == .queued })
    else { return nil }
    var updated = records
    updated[index].status = .downloading
    updated[index].failure = nil
    try persist(updated)
    return records[index]
  }

  public func nextPage(for id: Int64) -> ArtworkDownloadPage? {
    guard let record = records.first(where: { $0.id == id }), record.status == .downloading,
      record.originals.indices.contains(record.completedPages)
    else { return nil }
    return ArtworkDownloadPage(
      index: record.completedPages, source: record.originals[record.completedPages])
  }

  public func save(_ data: Data, page: ArtworkDownloadPage, for id: Int64) throws {
    try open()
    let index = try activeRecord(for: id, page: page)
    guard Self.isImage(data, ext: page.source.pathExtension.lowercased()) else {
      throw ArtworkDownloadError.invalidImage
    }
    try FileManager.default.createDirectory(at: folder(for: id), withIntermediateDirectories: true)
    try data.write(to: fileURL(for: records[index], index: page.index), options: .atomic)
    try finishPage(recordAt: index)
  }

  public func transfer(
    _ page: ArtworkDownloadPage, for id: Int64, with client: PixivClient,
    route: PixivImageRoute = .official, allowsCellularAccess: Bool = true
  ) async throws {
    try open()
    let initialIndex = try activeRecord(for: id, page: page)
    guard transfers.insert(id).inserted else { throw CancellationError() }
    defer { transfers.remove(id) }
    let output = fileURL(for: records[initialIndex], index: page.index)
    let partial = output.appendingPathExtension("partial")
    let metadata = partial.appendingPathExtension("json")
    try FileManager.default.createDirectory(at: folder(for: id), withIntermediateDirectories: true)

    let origin = try route.destination(for: page.source)
    while true {
      try Task.checkCancellation()
      let index = try activeRecord(for: id, page: page)
      let saved = readPartial(at: partial, metadata: metadata).flatMap { checkpoint in
        (checkpoint.image.origin ?? page.source) == origin ? checkpoint : nil
      }
      if let saved, saved.offset == saved.image.length {
        try finishPartial(partial, metadata: metadata, output: output, recordAt: index)
        return
      }
      let response = try await client.originalImageBytes(
        at: page.source, offset: saved?.offset ?? 0, partial: saved?.image, route: route,
        allowsCellularAccess: allowsCellularAccess)
      try Task.checkCancellation()
      _ = try activeRecord(for: id, page: page)
      switch response {
      case .complete(let data):
        try save(data, page: page, for: id)
        clearPartial(partial, metadata: metadata)
        return
      case .partial(let data, let image):
        if saved == nil {
          clearPartial(partial, metadata: metadata)
          try JSONEncoder().encode(image).write(to: metadata, options: .atomic)
          try data.write(to: partial, options: .atomic)
        } else {
          let file = try FileHandle(forWritingTo: partial)
          defer { try? file.close() }
          try file.seekToEnd()
          try file.write(contentsOf: data)
        }
      case .restart:
        clearPartial(partial, metadata: metadata)
        let retry = try await client.originalImageBytes(
          at: page.source, useRange: false, route: route, allowsCellularAccess: allowsCellularAccess)
        try Task.checkCancellation()
        guard case .complete(let data) = retry else { throw PixivError.unexpectedResponse }
        try save(data, page: page, for: id)
        return
      }
    }
  }

  private func activeRecord(for id: Int64, page: ArtworkDownloadPage) throws -> Int {
    guard let index = records.firstIndex(where: { $0.id == id }),
      records[index].status == .downloading, records[index].completedPages == page.index,
      records[index].originals.indices.contains(page.index),
      records[index].originals[page.index] == page.source
    else { throw CancellationError() }
    return index
  }

  private func finishPage(recordAt index: Int) throws {
    var updated = records
    updated[index].completedPages += 1
    if updated[index].completedPages == updated[index].pageCount {
      updated[index].status = .complete
    }
    try persist(updated)
  }

  private func readPartial(at part: URL, metadata: URL) -> (
    offset: Int, image: ImageRepresentation
  )? {
    guard let properties = try? FileManager.default.attributesOfItem(atPath: part.path),
      let size = (properties[.size] as? NSNumber)?.intValue,
      let bytes = try? Data(contentsOf: metadata),
      let image = try? JSONDecoder().decode(ImageRepresentation.self, from: bytes),
      size > 0, size <= image.length, image.length <= ImageTransfer.maxBytes,
      !image.validator.isEmpty
    else { return nil }
    return (size, image)
  }

  private func finishPartial(_ part: URL, metadata: URL, output: URL, recordAt index: Int) throws {
    let handle = try FileHandle(forReadingFrom: part)
    defer { try? handle.close() }
    guard let signature = try handle.read(upToCount: 12),
      Self.isImage(signature, ext: output.pathExtension)
    else {
      clearPartial(part, metadata: metadata)
      throw ArtworkDownloadError.invalidImage
    }
    if FileManager.default.fileExists(atPath: output.path) {
      try FileManager.default.removeItem(at: output)
    }
    try FileManager.default.moveItem(at: part, to: output)
    try finishPage(recordAt: index)
    try? FileManager.default.removeItem(at: metadata)
  }

  private func clearPartial(_ part: URL, metadata: URL) {
    try? FileManager.default.removeItem(at: part)
    try? FileManager.default.removeItem(at: metadata)
  }

  public func pause(_ id: Int64) throws {
    try transition(id, from: [.queued, .downloading], to: .paused)
  }

  public func requeueInterruptedTransfer(_ id: Int64) throws {
    try transition(id, from: [.downloading], to: .queued)
  }

  public func fail(_ id: Int64, message: String) throws {
    try transition(id, from: [.downloading], to: .failed, failure: message)
  }

  public func resume(_ id: Int64) throws {
    try transition(id, from: [.failed, .paused], to: .queued)
  }

  public func apply(_ action: DownloadQueueAction, to ids: Set<Int64>) throws {
    try open()
    var updated = records
    var changed = false
    for index in updated.indices {
      let item = updated[index]
      guard ids.contains(item.id), action.scope.includes(item.status) else { continue }
      updated[index].status = action == .pause ? .paused : .queued
      updated[index].failure = nil
      changed = true
    }
    if changed { try persist(updated) }
  }

  public func remove(_ id: Int64) throws {
    try remove([id], matching: .all)
  }

  public func remove(_ ids: Set<Int64>, matching filter: DownloadFilter) throws {
    try open()
    let selected = records.filter { ids.contains($0.id) && filter.includes($0.status) }
    guard !selected.isEmpty else { return }
    let removedIDs = Set(selected.map(\.id))
    let manager = FileManager.default
    try recoverRemoval(keeping: records)
    try manager.createDirectory(at: removalDirectory, withIntermediateDirectories: false)
    do {
      // A single manifest write commits the batch. On interruption the persisted
      // IDs determine which staged directories need to be moved back.
      for id in removedIDs {
        let source = folder(for: id)
        if manager.fileExists(atPath: source.path) {
          try manager.moveItem(at: source, to: removalDirectory.appending(path: String(id)))
        }
      }
      try persist(records.filter { !removedIDs.contains($0.id) })
    } catch {
      opened = false
      try recoverRemoval(keeping: records)
      throw error
    }
    do {
      try manager.removeItem(at: removalDirectory)
    } catch {
      // Clean up the committed removal before an ID can be reused.
      opened = false
      throw error
    }
  }

  private var removalDirectory: URL {
    root.appending(path: ".removing", directoryHint: .isDirectory)
  }

  private func recoverRemoval(keeping saved: [ArtworkDownload]) throws {
    let manager = FileManager.default
    guard manager.fileExists(atPath: removalDirectory.path) else { return }
    let ids = Set(saved.map(\.id))
    for staged in try manager.contentsOfDirectory(at: removalDirectory, includingPropertiesForKeys: nil) {
      guard let id = Int64(staged.lastPathComponent), id > 0, ids.contains(id) else { continue }
      try manager.moveItem(at: staged, to: folder(for: id))
    }
    try manager.removeItem(at: removalDirectory)
  }

  public func files(for id: Int64) throws -> [URL] {
    try open()
    guard let record = records.first(where: { $0.id == id }), record.status == .complete
    else { throw ArtworkDownloadError.incomplete }
    let files = record.originals.indices.map { fileURL(for: record, index: $0) }
    guard files.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) })
    else { throw ArtworkDownloadError.incomplete }
    return files
  }

  public func exportArchive(
    ids: Set<Int64>, template: String, captions: Bool, to destination: URL
  ) throws {
    let selected = try exportSelection(ids)
    let archive = try Archive(url: destination, accessMode: .create)
    do {
      for item in selected {
        try Task.checkCancellation()
        let images = try files(for: item.id)
        try DownloadArchive.add(
          item, images: images, template: template, captions: captions, to: archive)
      }
    } catch {
      try? FileManager.default.removeItem(at: destination)
      throw error
    }
  }

  public func exportFolder(
    ids: Set<Int64>, template: String, captions: Bool, inside directory: URL
  ) throws -> URL {
    let selected = try exportSelection(ids).map { item in
      (item, try files(for: item.id))
    }
    let name = "PixShaft-\(UUID().uuidString.prefix(8))"
    func write(_ parent: URL) throws -> URL {
      try Task.checkCancellation()
      let output = parent.appending(path: name, directoryHint: .isDirectory)
      try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
      do {
        for (item, images) in selected {
          try Task.checkCancellation()
          try DownloadArchive.copyToFolder(
            item, images: images, template: template, captions: captions, inside: output)
        }
        try Task.checkCancellation()
        return output
      } catch {
        try? FileManager.default.removeItem(at: output)
        throw error
      }
    }

    #if canImport(Darwin)
      let coordinator = NSFileCoordinator(filePresenter: nil)
      var coordinationError: NSError?
      var result: Result<URL, any Error>?
      coordinator.coordinate(writingItemAt: directory, options: [], error: &coordinationError) { resolved in
        result = Result { try write(resolved) }
      }
      if let result { return try result.get() }
      throw (coordinationError as (any Error)?) ?? CocoaError(.fileWriteUnknown)
    #else
      return try write(directory)
    #endif
  }

  private func exportSelection(_ ids: Set<Int64>) throws -> [ArtworkDownload] {
    try open()
    let selected = records.filter { ids.contains($0.id) }
    guard !selected.isEmpty, selected.count == ids.count,
      selected.allSatisfy({ $0.status == .complete })
    else { throw ArtworkDownloadError.incomplete }
    return selected
  }

  private func transition(
    _ id: Int64, from current: [ArtworkDownload.Status], to next: ArtworkDownload.Status,
    failure: String? = nil
  ) throws {
    try open()
    guard let index = records.firstIndex(where: { $0.id == id }),
      current.contains(records[index].status)
    else { return }
    var updated = records
    updated[index].status = next
    updated[index].failure = failure
    try persist(updated)
  }

  private func open() throws {
    guard !opened else { return }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    guard FileManager.default.fileExists(atPath: manifest.path) else {
      opened = true
      return
    }
    let saved = try JSONDecoder().decode([ArtworkDownload].self, from: Data(contentsOf: manifest))
    try recoverRemoval(keeping: saved)
    var ids = Set<Int64>()
    let verified = saved.filter {
      $0.id > 0 && !$0.originals.isEmpty && $0.originals.allSatisfy(ArtworkDownload.supports)
        && ids.insert($0.id).inserted
    }.map(recover)
    try persist(verified)
    opened = true
  }

  private func recover(_ original: ArtworkDownload) -> ArtworkDownload {
    var record = original
    record.completedPages =
      record.originals.indices.prefix { index in
        let metadata = try? fileURL(for: record, index: index).resourceValues(forKeys: [
          .fileSizeKey
        ])
        return (metadata?.fileSize ?? 0) > 0
      }.count
    if record.completedPages == record.pageCount {
      record.status = .complete
      record.failure = nil
    } else if record.status == .downloading || record.status == .complete {
      record.status = .queued
      record.failure = nil
    }
    return record
  }

  private func persist(_ downloads: [ArtworkDownload]) throws {
    let data = try JSONEncoder().encode(downloads)
    try data.write(to: manifest, options: .atomic)
    records = downloads
  }

  private var manifest: URL { root.appending(path: "queue.json") }

  private func folder(for id: Int64) -> URL {
    root.appending(path: String(id), directoryHint: .isDirectory)
  }

  private func fileURL(for record: ArtworkDownload, index: Int) -> URL {
    let ext = record.originals[index].pathExtension.lowercased()
    return folder(for: record.id).appending(path: "pixiv-\(record.id)-p\(index + 1).\(ext)")
  }

  private static func isImage(_ data: Data, ext: String) -> Bool {
    switch ext {
    case "jpg", "jpeg": data.starts(with: [0xFF, 0xD8, 0xFF])
    case "png": data.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    case "gif": data.starts(with: "GIF87a".utf8) || data.starts(with: "GIF89a".utf8)
    case "webp": data.starts(with: "RIFF".utf8) && data.dropFirst(8).starts(with: "WEBP".utf8)
    case "avif":
      data.dropFirst(4).starts(with: "ftypavif".utf8)
        || data.dropFirst(4).starts(with: "ftypavis".utf8)
    default: false
    }
  }
}
