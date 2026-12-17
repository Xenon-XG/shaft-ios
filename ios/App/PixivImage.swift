import ImageIO
import PixShaftCore
import SwiftUI
import UIKit

@MainActor
final class ArtworkImageCache {
  static let shared = ArtworkImageCache()
  private let cache = NSCache<NSString, UIImage>()
  private let thumbnails = URLCache(
    memoryCapacity: 0, diskCapacity: 64 * 1024 * 1024,
    directory: URL.cachesDirectory.appending(
      path: "PixShaft/Thumbnails", directoryHint: .isDirectory))

  private init() { cache.totalCostLimit = 48 * 1024 * 1024 }

  func image(at url: URL, size: Int, client: PixivClient, route: PixivImageRoute, cacheThumbnail: Bool = false) async throws
    -> UIImage
  {
    let destination = try route.destination(for: url)
    let key = "\(size):\(destination.absoluteString)" as NSString
    if let cached = cache.object(forKey: key) { return cached }
    let request = cacheThumbnail || size <= 480 ? URLRequest(url: destination) : nil
    let cached = request.flatMap { thumbnails.cachedResponse(for: $0)?.data }
    let data: Data
    if let cached {
      data = cached
    } else {
      data = try await client.image(at: url, route: route)
    }
    let image: UIImage
    do {
      image = try await thumbnail(size: size) { CGImageSourceCreateWithData(data as CFData, nil) }
    } catch {
      if let request, !Task.isCancelled { thumbnails.removeCachedResponse(for: request) }
      throw error
    }
    try Task.checkCancellation()
    cache.setObject(image, forKey: key, cost: image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0)
    if let request, cached == nil, data.count <= 512 * 1024 {
      let response = URLResponse(
        url: destination, mimeType: nil, expectedContentLength: data.count, textEncodingName: nil)
      thumbnails.storeCachedResponse(
        CachedURLResponse(response: response, data: data), for: request)
    }
    return image
  }

  func localImage(at file: URL, size: Int, cacheThumbnail: Bool = false) async throws -> UIImage {
    var key: NSString?
    if cacheThumbnail {
      let version = await Task.detached(priority: .utility) { () -> String? in
        let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        guard let date = values?.contentModificationDate, let bytes = values?.fileSize else { return nil }
        return "\(date.timeIntervalSinceReferenceDate):\(bytes)"
      }.value
      try Task.checkCancellation()
      if let version {
        let identifier = "\(size):\(file.absoluteString):\(version)" as NSString
        if let cached = cache.object(forKey: identifier) { return cached }
        key = identifier
      }
    }
    let image = try await thumbnail(size: size) { CGImageSourceCreateWithURL(file as CFURL, nil) }
    if let key {
      cache.setObject(image, forKey: key, cost: image.cgImage.map { $0.bytesPerRow * $0.height } ?? 0)
    }
    return image
  }

  private func thumbnail(size: Int, source: @escaping @Sendable () -> CGImageSource?) async throws
    -> UIImage
  {
    let decoder = Task.detached(priority: .utility) {
      try Task.checkCancellation()
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: size,
        kCGImageSourceShouldCacheImmediately: true,
      ]
      guard let source = source(),
        let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
      else { throw PixivError.unexpectedResponse }
      return DecodedImage(image: image)
    }
    let decoded = try await withTaskCancellationHandler {
      try await decoder.value.image
    } onCancel: {
      decoder.cancel()
    }
    try Task.checkCancellation()
    return UIImage(cgImage: decoded)
  }

  // CGImage is immutable and the decoder transfers ownership to the UI.
  private struct DecodedImage: @unchecked Sendable { let image: CGImage }
}

/// A bounded speculative deck shared by this search result page and its cells.
/// A visible card joins its exact running read rather than starting it again.
/// Limit speculative concurrency and let visible cards bypass unstarted slots.
@MainActor
final class SearchCoverWarmup {
  enum Lane: Hashable { case ordinary, eligible }

  private struct Key: Hashable {
    let url: URL
    let pixels: Int
    let route: PixivImageRoute
    let lane: Lane
  }

  private struct Entry {
    let key: Key
    let artworkID: Int64
  }

  private var wave = UUID()
  private var queued: [Entry] = []
  private var running: [Key: Task<UIImage?, Never>] = [:]
  private var ready: [Key: UIImage] = [:]
  private var client: PixivClient?

  func discard() {
    wave = UUID()
    queued.removeAll()
    for read in running.values { read.cancel() }
    running.removeAll()
    ready.removeAll()
    client = nil
  }

  func prepare(_ works: [Artwork], lane: Lane, client: PixivClient,
               route: PixivImageRoute, square: Bool, downloaded: Set<Int64>) {
    guard !works.isEmpty else { return }
    // Only warm the beginning of one newly received page, not every row.
    // Keep active work until its subscribers settle; at most 3 reads/resource
    // decodes are speculative and at most 7 candidates can wait behind them.
    var keys = Set<Key>()
    var next: [Entry] = []
    let pixels = lane == .eligible ? 840 : square ? 480 : 760
    for work in works.prefix(12) {
      guard lane == .eligible || !downloaded.contains(work.id),
            let url = square ? work.thumbnail : work.uncroppedThumbnail ?? work.thumbnail
      else { continue }
      let key = Key(url: url, pixels: pixels, route: lane == .eligible ? .official : route, lane: lane)
      guard keys.insert(key).inserted else { continue }
      if running[key] == nil, ready[key] == nil {
        next.append(.init(key: key, artworkID: work.id))
      }
      if keys.count == 7 { break }
    }
    ready = ready.filter { keys.contains($0.key) }
    queued = next
    self.client = client
    pump()
  }

  /// Nil means this card follows its ordinary on-screen loader. A waiting
  /// speculative read is removed if a visible card overtakes the queue.
  func image(at url: URL, size: Int, route: PixivImageRoute, lane: Lane) async -> UIImage? {
    let key = Key(url: url, pixels: size, route: route, lane: lane)
    if let image = ready[key] { return image }
    if let read = running[key] {
      let receipt = wave
      let image = await read.value
      return receipt == wave && !Task.isCancelled ? image : nil
    }
    queued.removeAll { $0.key == key }
    return nil
  }

  private func pump() {
    guard let client else { return }
    while running.count < 3, !queued.isEmpty {
      let entry = queued.removeFirst()
      let key = entry.key
      let receipt = wave
      running[key] = Task(priority: .utility) { @MainActor [weak self] in
        guard !Task.isCancelled else { return nil }
        #if DEBUG && targetEnvironment(simulator)
        if GalleryMotionFixture.searchRunway { GalleryMotionFixture.note("searchWarmStart", id: entry.artworkID) }
        #endif
        let image: UIImage?
        if key.lane == .eligible {
          image = await Self.protectedImage(at: key.url, size: key.pixels, client: client, priority: .utility)
        } else {
          image = try? await ArtworkImageCache.shared.image(
            at: key.url, size: key.pixels, client: client, route: key.route, cacheThumbnail: true)
        }
        guard let self, self.wave == receipt, !Task.isCancelled else { return nil }
        self.running[key] = nil
        // Eligible covers exist only in the active page's memory, and are
        // never passed to the shared cache or a proxy.
        if let image, self.ready.count < 7 { self.ready[key] = image }
        #if DEBUG && targetEnvironment(simulator)
        if GalleryMotionFixture.searchRunway, image != nil {
          GalleryMotionFixture.note("searchWarmReady", id: entry.artworkID)
        }
        #endif
        self.pump()
        return image
      }
    }
  }

  static func protectedImage(at url: URL, size: Int, client: PixivClient,
                             priority: TaskPriority = .userInitiated) async -> UIImage? {
    guard !Task.isCancelled, let bytes = try? await client.image(at: url, route: .official),
          !Task.isCancelled else { return nil }
    let decoder = Task.detached(priority: priority) { decode(bytes, size: size) }
    let bitmap = await withTaskCancellationHandler { await decoder.value } onCancel: { decoder.cancel() }
    guard !Task.isCancelled, let bitmap else { return nil }
    return UIImage(cgImage: bitmap.image)
  }

  private struct Decoded: @unchecked Sendable { let image: CGImage }

  private nonisolated static func decode(_ data: Data, size: Int) -> Decoded? {
    guard !Task.isCancelled, let source = CGImageSourceCreateWithData(
      data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary
    ), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: size,
      kCGImageSourceShouldCacheImmediately: true,
    ] as CFDictionary), !Task.isCancelled else { return nil }
    return Decoded(image: image)
  }
}

private struct SearchWarmupKey: EnvironmentKey {
  static let defaultValue: SearchCoverWarmup? = nil
}

extension EnvironmentValues {
  var searchCoverWarmup: SearchCoverWarmup? {
    get { self[SearchWarmupKey.self] }
    set { self[SearchWarmupKey.self] = newValue }
  }
}

/// A manual Home refresh is a change of pictures, not a change from pictures
/// to empty frames. Prepare a bounded first wave while the old model is still
/// on screen. The new cells adopt these exact reads, including late responses.
@MainActor
final class GalleryRefreshHandoff {
  @Observable @MainActor
  final class Tile {
    let id: Int64
    let url: URL
    let size: Int
    let route: PixivImageRoute
    let index: Int
    @ObservationIgnored private(set) var read: Task<UIImage?, Never>?
    @ObservationIgnored private(set) var decoded: UIImage?
    @ObservationIgnored private(set) var finished = false
    private(set) var previous: UIImage?
    private(set) var oldWork: Artwork?
    private(set) var oldWasNew = false
    private(set) var exitsOutward = false
    private(set) var retreat: CGFloat = 0
    var holdsOutgoingCard: Bool { exitsOutward && previous != nil && oldWork != nil }
    private(set) var switchedLabel = false
    private(set) var landed = false

    init(id: Int64, url: URL, size: Int, route: PixivImageRoute, index: Int, client: PixivClient) {
      self.id = id
      self.url = url
      self.size = size
      self.route = route
      self.index = index
      read = Task { @MainActor [weak self] in
        let image = try? await ArtworkImageCache.shared.image(
          at: url, size: size, client: client, route: route, cacheThumbnail: true)
        self?.decoded = image
        self?.finished = true
        #if DEBUG && targetEnvironment(simulator)
        GalleryMotionFixture.note(image == nil ? "prepareFailed" : "prepared", id: id)
        #endif
        return image
      }
    }

    func keep(_ image: UIImage?, work: Artwork?, manual: Bool, wasNew: Bool) {
      previous = image
      oldWork = image == nil ? nil : work
      exitsOutward = manual
      oldWasNew = wasNew
    }

    // Recede only after the incoming, visible bitmap has claimed the
    // regular handoff. This is not a timer started by a tap or a JSON reply.
    func recede(to edge: Int, after stagger: Double) {
      guard holdsOutgoingCard, !landed, retreat == 0 else { return }
      #if DEBUG && targetEnvironment(simulator)
      GalleryMotionFixture.note("departure", id: id, x: Double(edge))
      #endif
      withAnimation(.timingCurve(0.32, 0.05, 0.25, 1, duration: 0.39).delay(stagger)) {
        retreat = CGFloat(edge)
      }
    }

    func captionArrives() {
      guard !landed else { return }
      withAnimation(.easeInOut(duration: 0.19)) { switchedLabel = true }
    }

    func settle() {
      guard !landed else { return }
      previous = nil
      oldWork = nil
      switchedLabel = true
      landed = true
      read = nil
      decoded = nil
    }

    func invalidate() {
      read?.cancel()
      settle()
    }
  }

  private weak var scope: ArtworkArrivalQueue?
  private var tiles: [Int64: Tile] = [:]
  private var wave = UUID()

  func discard() {
    wave = UUID()
    for prior in tiles.values { prior.invalidate() }
    tiles.removeAll()
    scope = nil
  }

  func keepsTracks(in queue: ArtworkArrivalQueue?) -> Bool {
    guard let queue else { return false }
    return scope === queue
  }

  func tile(for id: Int64, queue: ArtworkArrivalQueue?) -> Tile? {
    guard let queue, scope === queue, let entry = tiles[id], !entry.landed else { return nil }
    return entry
  }

  // Newly decoded replacements inherit a visible predecessor's masonry
  // rail. A new portrait ratio must not make an old card jump across lanes.
  func priorTracks(in queue: ArtworkArrivalQueue?) -> [Int64: Int64] {
    guard keepsTracks(in: queue) else { return [:] }
    var tracks: [Int64: Int64] = [:]
    for tile in tiles.values where tile.holdsOutgoingCard {
      tracks[tile.id] = tile.oldWork?.id
    }
    return tracks
  }

  func prepare(_ incoming: [Artwork], replacing old: [Artwork], in queue: ArtworkArrivalQueue,
               square: Bool, downloaded: Set<Int64>, client: PixivClient,
               route: PixivImageRoute, manual: Bool, oldRelated: Set<Int64>) async throws {
    guard !old.isEmpty, !incoming.isEmpty else { return }
    let known = Set(old.map(\.id))
    let retained = Set(incoming.map(\.id))
    var fresh: [Int64: Tile] = [:]
    var predecessors: [Int64: Int64] = [:]
    for (index, work) in incoming.prefix(10).enumerated() {
      guard fresh.count < 8, !known.contains(work.id), fresh[work.id] == nil,
            !downloaded.contains(work.id),
            let url = square ? work.thumbnail : (work.uncroppedThumbnail ?? work.thumbnail) else { continue }
      fresh[work.id] = Tile(id: work.id, url: url, size: square ? 480 : 760,
                            route: route, index: fresh.count, client: client)
      if old.indices.contains(index), !retained.contains(old[index].id) {
        predecessors[work.id] = old[index].id
      }
    }
    guard !fresh.isEmpty else { return }
    // A stalled server must never block the page. Do not put these reads
    // in a structured group that waits for uncancellable stragglers on exit.
    let deadline = CACurrentMediaTime() + 2.2
    do {
      while fresh.values.contains(where: { !$0.finished }) && CACurrentMediaTime() < deadline {
        try await Task.sleep(for: .milliseconds(20))
      }
      try Task.checkCancellation()
    } catch {
      for item in fresh.values { item.invalidate() }
      throw error
    }

    // Take only already-visible, already-filtered covers from this exact
    // gallery. No view snapshot, credentials, captions or on-disk copy.
    let visible = GalleryImagePlane.Plane.visibleImages(in: queue)
    for (new, previous) in predecessors {
      fresh[new]?.keep(visible[previous], work: old.first { $0.id == previous },
                       manual: manual, wasNew: oldRelated.contains(previous))
      #if DEBUG && targetEnvironment(simulator)
      if visible[previous] != nil {
        GalleryMotionFixture.note("retainedCover", id: new, x: Double(previous))
      }
      #endif
    }
    for prior in tiles.values where !prior.landed { prior.invalidate() }
    let key = UUID()
    wave = key
    scope = queue
    tiles = fresh
    #if DEBUG && targetEnvironment(simulator)
    GalleryMotionFixture.note("swapReady", id: Int64(fresh.count),
                              x: Double(fresh.values.filter { $0.decoded != nil }.count))
    #endif
    // A very late cover relinquishes the old identity even if no cell
    // claims its read. The normal image loader handles the failure state.
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .seconds(4))
      guard let self, self.wave == key else { return }
      for tile in self.tiles.values where !tile.landed { tile.settle() }
      self.tiles.removeAll()
    }
  }
}

private struct GalleryRefreshKey: EnvironmentKey {
  static let defaultValue: GalleryRefreshHandoff? = nil
}
private struct GalleryRefreshTileKey: EnvironmentKey {
  static let defaultValue: GalleryRefreshHandoff.Tile? = nil
}
extension EnvironmentValues {
  var galleryRefreshHandoff: GalleryRefreshHandoff? {
    get { self[GalleryRefreshKey.self] }
    set { self[GalleryRefreshKey.self] = newValue }
  }
  var galleryRefreshTile: GalleryRefreshHandoff.Tile? {
    get { self[GalleryRefreshTileKey.self] }
    set { self[GalleryRefreshTileKey.self] = newValue }
  }
}

struct PixivImage: View {
  @Environment(\.searchCoverWarmup) private var searchWarmup
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  @Environment(DownloadStore.self) private var downloads
  let url: URL?
  let maxPixels: Int
  let label: String
  var contentMode: ContentMode = .fit
  var showsRetry = false
  var allowsZoom = false
  var cacheThumbnail = false
  var localFile: URL? = nil
  var downloadedCoverID: Int64? = nil
  var galleryArtworkID: Int64? = nil
  var openingCover: UIImage? = nil
  @Environment(\.galleryLaunch) private var launch
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @State private var loadReceipt = UUID()
  @Environment(\.galleryArrivals) private var arrivals
  @Environment(\.galleryCardSurface) private var cardSurface
  @Environment(\.galleryRefreshTile) private var handoff
  @State private var loadedKey: LoadKey?

  @State private var image: UIImage?
  @State private var failed = false
  @State private var retryCount = 0

  private struct LoadKey: Hashable {
    let url: URL?
    let localFile: URL?
    let downloadedCoverID: Int64?
    let retry: Int
    let pixels: Int
    let route: PixivImageRoute
  }

  var body: some View {
    let key = LoadKey(url: url, localFile: localFile, downloadedCoverID: downloadedCoverID,
                      retry: retryCount, pixels: maxPixels, route: preferences.imageRoute)
    let ticket = handoff.flatMap { tile in
      tile.id == galleryArtworkID && tile.url == url && tile.size == maxPixels
        && tile.route == key.route && downloadedCoverID == nil && key.retry == 0 ? tile : nil
    }
    // A recycled cell must not present yesterday's bitmap under today's
    // title for the frame before SwiftUI starts its replacement .task.
    let current = (loadedKey == key ? image : nil) ?? ticket?.decoded
    ZStack {
      Color.clear.overlay {
        if ticket?.holdsOutgoingCard == true {
          // The outgoing image, caption, heart and badges are one retained
          // surface behind this layer, not a stationary second bitmap.
          Color.clear
        } else if let previous = ticket?.previous {
          Image(uiImage: previous).resizable().scaledToFill().accessibilityHidden(true)
        } else if let ticket, !ticket.landed || failed {
          ShaftTheme.background
        } else {
          ShaftTheme.placeholder
        }
      }
      if let id = galleryArtworkID, let arrivals {
        // The plane observes the *slot*, even before the image exists.
        // Entering a visible placeholder arms a direction, never a clock.
        GalleryBitmap(image: current, id: id, queue: arrivals, transfer: ticket)
          .accessibilityLabel(label)
          .onChange(of: current, initial: true) { _, picture in
            if let picture, let launch, launch.id == id { launch.cover = picture }
          }
      } else {
        if let openingCover {
          Image(uiImage: openingCover).resizable().aspectRatio(contentMode: contentMode)
            .accessibilityHidden(true)
        }
        if let current {
          if allowsZoom {
            ZoomableArtwork(image: current, label: label)
          } else {
            Image(uiImage: current)
              .resizable()
              .aspectRatio(contentMode: contentMode)
              .accessibilityLabel(label)
              .transition(.opacity)
          }
        }
      }
      if current == nil && openingCover == nil {
        if failed || (url == nil && localFile == nil && downloadedCoverID == nil) {
          if showsRetry {
            Button {
              retryCount += 1
            } label: {
              Label("重试加载图片", systemImage: "arrow.clockwise")
                .font(.subheadline)
                .frame(minHeight: 48)
            }
          } else {
            Image(systemName: "photo")
              .foregroundStyle(ShaftTheme.muted)
              .accessibilityHidden(true)
          }
        } else if galleryArtworkID == nil {
          ProgressView().accessibilityHidden(!showsRetry)
        }
      }
    }
    .clipped()
    .task(id: key) {
      // A tab or detail round trip can restart a .task without a new URL.
      if loadedKey == key, image != nil { return }
      let request = UUID()
      loadReceipt = request
      @MainActor func accept(_ picture: UIImage) {
        guard !Task.isCancelled, request == loadReceipt else { return }
        // Only a non-gallery still image fades here. The gallery owns every
        // other transition. Never apply this to the zoomable viewer.
        let soft = galleryArtworkID == nil && !allowsZoom && !reduceMotion
        withAnimation(soft ? .easeOut(duration: 0.22) : nil) {
          loadedKey = key
          image = picture
        }
        #if DEBUG && targetEnvironment(simulator)
        if openingCover != nil { GalleryMotionFixture.note("detailSharp", id: Int64(maxPixels)) }
        #endif
      }
      failed = false
      loadedKey = nil
      image = nil
      if let ticket, let read = ticket.read {
        let copy = await read.value
        guard !Task.isCancelled, request == loadReceipt else { return }
        if let copy {
          accept(copy)
        } else {
          failed = true
          ticket.settle()
        }
        return
      }
      if let handoff, !handoff.landed { handoff.settle() }
      var preferredFile = localFile
      if preferredFile == nil, let downloadedCoverID {
        preferredFile = try? await downloads.files(for: downloadedCoverID).first
      }
      guard !Task.isCancelled else { return }
      if let preferredFile, let local = try? await ArtworkImageCache.shared.localImage(
        at: preferredFile, size: maxPixels, cacheThumbnail: cacheThumbnail)
      {
        accept(local)
        return
      }
      guard !Task.isCancelled else { return }
      guard let url else {
        failed = true
        settleUnavailableSurface()
        return
      }
      if galleryArtworkID != nil, cacheThumbnail, let searchWarmup,
         let prepared = await searchWarmup.image(at: url, size: maxPixels, route: key.route, lane: .ordinary) {
        accept(prepared)
        return
      }
      guard !Task.isCancelled, request == loadReceipt else { return }
      do {
        let loaded = try await ArtworkImageCache.shared.image(
          at: url, size: maxPixels, client: session.client, route: preferences.imageRoute, cacheThumbnail: cacheThumbnail
        )
        try Task.checkCancellation()
        accept(loaded)
      } catch {
        if !Task.isCancelled, request == loadReceipt {
          failed = true
          settleUnavailableSurface()
        }
      }
    }
  }

  private func settleUnavailableSurface() {
    guard let id = galleryArtworkID, let cardSurface, cardSurface.waiting else { return }
    arrivals?.settleUnavailableSurface(id)
    cardSurface.settle()
  }
}

/// The publisher decides whether a picture is eligible and how it is
/// decoded. This path has no URL, client, cache, credential or disk key.
/// It can draw a guarded thumbnail without entering the normal loader.
struct GalleryReadingBitmap: View {
  let image: UIImage?
  let id: Int64
  @Environment(\.galleryArrivals) private var queue
  @Environment(\.galleryLaunch) private var launch

  var body: some View {
    Group {
      if let queue {
        GalleryBitmap(image: image, id: id, queue: queue, transfer: nil)
      } else if let image {
        Image(uiImage: image).resizable().scaledToFill()
      }
    }
    .onChange(of: image, initial: true) { _, decoded in
      if let launch, launch.id == id { launch.cover = decoded }
    }
  }
}

// Lazy stacks can decode a cell while it is still below the fold. Quantize
// geometry to three states; a scroll does not redraw every card every frame.
private struct GalleryBitmap: View {
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.galleryCardSurface) private var surface
  @Environment(\.galleryMakingRoom) private var makingRoom
  @State private var side = 0
  let image: UIImage?
  let id: Int64
  let queue: ArtworkArrivalQueue
  let transfer: GalleryRefreshHandoff.Tile?

  var body: some View {
    #if DEBUG && targetEnvironment(simulator)
    let reduced = systemReduceMotion || GalleryMotionFixture.reduceMotion
    #else
    let reduced = systemReduceMotion
    #endif
    // Decode in parallel while the tracks open; consume neither the
    // entrance nor a temporary, still-changing destination rectangle.
    GalleryImagePlane(image: image, id: id, queue: queue, side: makingRoom ? 0 : side,
                      reduced: reduced, surface: surface, transfer: transfer)
      .onGeometryChange(for: Int.self) { proxy in
        guard let viewport = proxy.bounds(of: .scrollView) else { return 1 }
        let frame = CGRect(origin: .zero, size: proxy.size)
        let visible = frame.intersection(viewport)
        guard visible.width > 0, visible.height >= min(18, frame.height) else { return 0 }
        let column = frame.midX < viewport.midX ? -1 : 1
        if frame.minY < viewport.minY - 2 { return column * 2 }
        if frame.maxY > viewport.maxY + 2 { return column * 3 }
        return column
      } action: { measured in
        side = measured
        #if DEBUG && targetEnvironment(simulator)
        if GalleryMotionFixture.searchRunway, measured != 0 {
          GalleryMotionFixture.note("searchVisible", id: id)
        }
        #endif
      }
    // Geometry is the only writer. While a detail or another tab covers
    // this page, its measured side stays valid: an equal rectangle will
    // not emit another change on return. Plane handles real detachments.
  }
}

@MainActor
func galleryHasVisibleSource(_ id: Int64, in queue: ArtworkArrivalQueue) -> Bool {
  GalleryImagePlane.Plane.hasVisibleSource(id, in: queue)
}

private struct GalleryImagePlane: UIViewRepresentable {
  let image: UIImage?
  let id: Int64
  let queue: ArtworkArrivalQueue
  let side: Int
  let reduced: Bool
  let surface: GalleryCardSurface?
  let transfer: GalleryRefreshHandoff.Tile?

  func makeUIView(context: Context) -> Plane { Plane(frame: .zero) }

  func updateUIView(_ view: Plane, context: Context) {
    view.display(image: image, id: id, queue: queue, side: side, reduced: reduced, surface: surface,
                 transfer: transfer)
  }

  // Use the card proposal, never the intrinsic bitmap dimensions.
  func sizeThatFits(_ proposal: ProposedViewSize, uiView: Plane, context: Context) -> CGSize? {
    proposal.replacingUnspecifiedDimensions()
  }

  final class Plane: UIView {
    private var artworkID: Int64?
    private var arrivalQueue: ArtworkArrivalQueue?
    private var direction = 0
    private var reduceMotion = false
    private let bitmap = UIImageView()
    private let animationKey = "gallery.image.entry"
    private var entry: ArtworkArrivalQueue.EdgeMotion?
    private var presented = false
    private var hasPainted = false
    private var waitingAtEdge = false

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      clipsToBounds = true
      bitmap.contentMode = .scaleAspectFill
      addSubview(bitmap)
    }

    required init?(coder: NSCoder) { return nil }

    override func layoutSubviews() {
      super.layoutSubviews()
      bitmap.frame = bounds
      if let flyingHolder, let scroll = scrollingSurface {
        let live = convert(bounds, to: scroll)
        if abs(live.width - flyingHolder.frame.width) > 1
          || abs(live.height - flyingHolder.frame.height) > 1
          || abs(live.minX - flyingHolder.frame.minX) > 1
          || abs(live.minY - flyingHolder.frame.minY) > 1 {
          finishArrival()
        }
      }
      revealIfReady()
    }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window == nil {
        Self.displayed.remove(self)
        leave()
        finishArrival()
      } else {
        Self.displayed.add(self)
        revealIfReady()
      }
    }

    private func leave() {
      if let id = artworkID, presented { arrivalQueue?.didLeave(id) }
      entry = nil
      presented = false
      waitingAtEdge = false
    }

    func display(image: UIImage?, id: Int64, queue: ArtworkArrivalQueue, side: Int, reduced: Bool,
                 surface: GalleryCardSurface?, transfer: GalleryRefreshHandoff.Tile?) {
      if artworkID != id || arrivalQueue !== queue {
        leave()
        finishArrival()
        artworkID = id
        arrivalQueue = queue
        hasPainted = false
        bitmap.image = nil
      }
      if bitmap.image !== image {
        finishArrival()
        bitmap.image = image
        #if DEBUG && targetEnvironment(simulator)
        if image != nil { GalleryMotionFixture.note("decoded", id: id) }
        #endif
      }
      self.surface = surface
      self.transfer = transfer
      direction = side.signum()
      reduceMotion = reduced
      if reduced || side == 0 { finishArrival() }
      if side == 0 {
        leave()
      } else if entry == nil {
        let edge = abs(side) == 2 ? -1 : abs(side) == 3 ? 1 : 0
        entry = queue.crossing(id, edge: edge, at: CACurrentMediaTime())
        waitingAtEdge = image == nil
        #if DEBUG && targetEnvironment(simulator)
        if waitingAtEdge && GalleryMotionFixture.traceReading {
          GalleryMotionFixture.note("waitingVisible", id: id, x: Double(edge))
        }
        #endif
      }
      revealIfReady()
    }

    // Resolve the source *at decode time*. A weak table holds neither images
    // nor cells and never mixes unrelated galleries, accounts or windows.
    private static let displayed = NSHashTable<Plane>.weakObjects()
    static func visibleImages(in queue: ArtworkArrivalQueue) -> [Int64: UIImage] {
      var pictures: [Int64: UIImage] = [:]
      for cell in displayed.allObjects {
        guard cell.arrivalQueue === queue, let id = cell.artworkID,
              cell.window != nil, cell.direction != 0, !cell.bitmap.isHidden,
              cell.surface?.waiting != true,
              let scroll = cell.scrollingSurface,
              cell.convert(cell.bounds, to: scroll).intersects(scroll.bounds) else { continue }
        pictures[id] = cell.bitmap.image
      }
      return pictures
    }
    static func hasVisibleSource(_ id: Int64, in queue: ArtworkArrivalQueue) -> Bool {
      displayed.allObjects.contains { plane in
        plane.artworkID == id && plane.arrivalQueue === queue && plane.window != nil
          && plane.direction != 0 && !plane.bitmap.isHidden && plane.surface?.waiting != true
      }
    }

    private var flyingHolder: CALayer?
    private var preparingID: UUID?
    private var flyingID: UUID?
    private var surface: GalleryCardSurface?
    private var transfer: GalleryRefreshHandoff.Tile?

    private func finishArrival() {
      bitmap.layer.removeAnimation(forKey: animationKey)
      if flyingHolder != nil || preparingID != nil {
        flyingHolder?.removeFromSuperlayer()
        flyingHolder = nil
        preparingID = nil
        flyingID = nil
        surface?.settleAfterLayout()
      }
    }

    private var scrollingSurface: UIScrollView? {
      var ancestor = superview
      while let node = ancestor {
        if let scroll = node as? UIScrollView { return scroll }
        ancestor = node.superview
      }
      return nil
    }

    private func prepareBloom(_ cue: ArtworkArrivalQueue.Cue, sourceID: Int64, id: Int64) {
      // Exit the updating SwiftUI hierarchy before constructing any UIKit
      // chrome. A cold decoder cannot consume another card's flight clock.
      let token = UUID()
      preparingID = token
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.032) { [weak self] in
        guard let self, self.preparingID == token else { return }
        self.preparingID = nil
        guard self.artworkID == id, self.direction != 0, !self.reduceMotion else {
          self.surface?.settle()
          return
        }
        self.bloom(cue, sourceID: sourceID, id: id)
      }
    }

    private func handOver(_ token: UUID) {
      guard flyingID == token, let holder = flyingHolder else { return }
      flyingID = nil
      surface?.settle(animateCaption: !reduceMotion)
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.055) { [weak self, weak holder] in
        holder?.removeFromSuperlayer()
        if self?.flyingHolder === holder { self?.flyingHolder = nil }
      }
    }

    private func bloom(_ cue: ArtworkArrivalQueue.Cue, sourceID: Int64, id: Int64) {
      guard cue.hasLiveOrigin, let window, let scroll = scrollingSurface,
            let image = bitmap.image?.cgImage, let queue = arrivalQueue,
            let surface, surface.waiting,
            let source = Self.displayed.allObjects.first(where: { plane in
              plane.artworkID == sourceID && plane.arrivalQueue === self.arrivalQueue
                && plane.window === window && plane.direction != 0 && !plane.bitmap.isHidden
                && plane.surface?.waiting != true && plane.scrollingSurface === scroll
            }) else { surface?.settleAfterLayout(); return }
      let sourceFrame = source.convert(source.bounds, to: scroll).intersection(scroll.bounds)
      let target = convert(bounds, to: scroll)
      guard sourceFrame.height >= 18, target.intersects(scroll.bounds),
            let route = RelatedArtworkPath(source: sourceFrame, target: target)
      else { surface.settleAfterLayout(); return }

      // The decoded bitmap is passed through directly. The small badges, heart,
      // rounded clipping and plate are all children of this *one* moving face.
      let travel = CABasicAnimation(keyPath: "transform")
      let scale = route.initialScale
      let delta = route.translation
      let initial = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: delta.x, ty: delta.y)
      travel.fromValue = NSValue(caTransform3D: CATransform3DMakeAffineTransform(initial))
      travel.toValue = NSValue(caTransform3D: CATransform3DIdentity)
      travel.timingFunction = CAMediaTimingFunction(controlPoints: 0.31, 0.12, 0.19, 1)
      travel.duration = cue.duration

      let holder = CALayer()
      let leaf = CALayer()
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      holder.frame = target
      holder.masksToBounds = !route.crossesSeam
      leaf.frame = holder.bounds
      leaf.contents = image
      leaf.contentsGravity = .resizeAspectFill
      surface.decorate(leaf, scale: window.screen.scale)
      holder.addSublayer(leaf)
      scroll.layer.addSublayer(holder)
      flyingHolder = holder
      let opacity = CABasicAnimation(keyPath: "opacity")
      opacity.fromValue = 0
      opacity.toValue = 1
      opacity.duration = cue.duration * 0.12
      // A relative begin time is resolved at Core Animation commit, not
      // against stale wall time from the previous layout or decoding pass.
      let now = CACurrentMediaTime()
      let delay = queue.presentationDelay(cue, now: now)
      travel.beginTime = delay
      travel.fillMode = .backwards
      opacity.beginTime = delay
      opacity.fillMode = .backwards
      let flight = CAAnimationGroup()
      flight.animations = [travel, opacity]
      flight.duration = cue.duration + delay
      let token = UUID()
      flyingID = token
      CATransaction.setCompletionBlock { [weak self] in
        Task { @MainActor [weak self] in self?.handOver(token) }
      }
      leaf.add(flight, forKey: animationKey)
      CATransaction.commit()

      #if DEBUG && targetEnvironment(simulator)
      if GalleryMotionFixture.bookmark {
        let time = now + delay
        GalleryMotionFixture.note("parent", id: id, x: Double(sourceID))
        GalleryMotionFixture.note("launch", id: id, x: time)
        GalleryMotionFixture.note("dx", id: id, x: delta.x)
        GalleryMotionFixture.note("dy", id: id, x: delta.y)
        if route.crossesSeam {
          GalleryMotionFixture.note("bridge", id: id, x: sourceFrame.contains(route.origin) ? 1 : 0)
        }
        for t in [0.105, 0.235, 0.425, 0.57] {
          let pause = max(0, time - CACurrentMediaTime() + t)
          DispatchQueue.main.asyncAfter(deadline: .now() + pause) { [weak self, weak leaf] in
            guard let self, self.artworkID == id, !self.bitmap.isHidden,
                  let layer = leaf?.presentation(), layer.contents != nil, layer.opacity > 0 else { return }
            GalleryMotionFixture.note("leafX", id: id, x: layer.transform.m41)
            GalleryMotionFixture.note("leafY", id: id, x: layer.transform.m42)
            GalleryMotionFixture.note("leafScale", id: id, x: layer.transform.m11)
            GalleryMotionFixture.note("inert", id: id, x: self.surface?.waiting == true ? 1 : 0)
          }
        }
      }
      #endif
    }

    /// The old decoded picture remains underneath. Starting overfilled by
    /// exactly twice the horizontal travel keeps both edges covered as the
    /// new texture glides inward and opens to its uncropped composition.
    private func exchange(_ ticket: GalleryRefreshHandoff.Tile, id: Int64) {
      let x = CGFloat(direction) * min(46, bounds.width * 0.21)
      let scale = 1 + 2 * abs(x) / max(1, bounds.width)
      var initial = CATransform3DMakeScale(scale, scale, 1)
      initial.m41 = x
      let stagger = Double(min(6, ticket.index)) * 0.075
      let retiring = ticket.holdsOutgoingCard
      let delay = stagger + (retiring ? 0.315 : 0.025)
      if retiring {
        // The predecessor recedes under the arriving art. Since the
        // incoming CA group is held at alpha zero until its lead-in,
        // there is no empty frame and no second draw of the old picture.
        let side = direction
        DispatchQueue.main.async { [weak self, weak ticket] in
          guard let self, let ticket, self.transfer === ticket,
                self.artworkID == id, self.direction != 0, !self.reduceMotion,
                self.window != nil else { return }
          ticket.recede(to: side, after: stagger)
        }
      }
      let span = 0.64
      let travel = CABasicAnimation(keyPath: "transform")
      travel.fromValue = NSValue(caTransform3D: initial)
      travel.toValue = NSValue(caTransform3D: CATransform3DIdentity)
      travel.beginTime = delay
      travel.fillMode = .backwards
      travel.duration = span
      travel.timingFunction = CAMediaTimingFunction(controlPoints: 0.21, 0.64, 0.23, 1.0)
      let dissolve = CABasicAnimation(keyPath: "opacity")
      dissolve.fromValue = 0
      dissolve.toValue = 1
      dissolve.duration = 0.46
      dissolve.beginTime = delay
      dissolve.fillMode = .backwards
      dissolve.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
      let movement = CAAnimationGroup()
      movement.animations = [travel, dissolve]
      movement.duration = span + delay
      // Begin relative to the actual CA commit, never to the JSON response.
      CATransaction.begin()
      CATransaction.setCompletionBlock { [weak ticket] in
        Task { @MainActor in
          #if DEBUG && targetEnvironment(simulator)
          GalleryMotionFixture.note("swapped", id: id)
          #endif
          ticket?.settle()
        }
      }
      bitmap.layer.add(movement, forKey: animationKey)
      CATransaction.commit()
      DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.18) { [weak ticket] in
        ticket?.captionArrives()
      }
      #if DEBUG && targetEnvironment(simulator)
      GalleryMotionFixture.note("exchange", id: id, x: Double(x))
      if GalleryMotionFixture.enabled {
        for t in [0.06, 0.15, 0.24, 0.33, 0.44, 0.57, 0.76] {
          DispatchQueue.main.asyncAfter(deadline: .now() + delay + t) { [weak self] in
            guard let self, self.artworkID == id, let layer = self.bitmap.layer.presentation(),
                  layer.contents != nil, !self.bitmap.isHidden else { return }
            GalleryMotionFixture.note("blend", id: id, x: Double(layer.opacity))
            GalleryMotionFixture.note("pixels", id: id, x: Double(layer.transform.m41))
            GalleryMotionFixture.note("hasPrior", id: id, x: self.transfer?.previous == nil ? 0 : 1)
          }
        }
      }
      #endif
    }

    // Ordinary browsing is deliberately separate from special one-shot
    // effects. Only bitmap pixels change: captions, targets and rails stay
    // put. A card moving back into view pulls near; a new lower card slips
    // in from its own side and below. No CPU blur or global animation.
    private func unfold(_ motion: ArtworkArrivalQueue.EdgeMotion, id: Int64) {
      guard !reduceMotion, motion != .steady else { return }
      let depth = motion == .history
      let onward = motion == .onward
      let dx = onward ? CGFloat(direction) * min(54, bounds.width * 0.30) : 0
      let dy = onward ? min(24, bounds.height * 0.13) : 0
      let scale: CGFloat = depth ? 0.79 : 1
      let span = depth ? 0.36 : onward ? 0.34 : 0.22
      let group = CAAnimationGroup()
      let alpha = CABasicAnimation(keyPath: "opacity")
      alpha.fromValue = depth && !waitingAtEdge ? 0.52 : 0
      alpha.toValue = 1
      alpha.duration = min(span, 0.23)
      alpha.timingFunction = CAMediaTimingFunction(name: .easeOut)
      group.animations = [alpha]
      if depth || onward {
        let travel = CABasicAnimation(keyPath: "transform")
        let start = CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: dx, ty: dy)
        travel.fromValue = NSValue(caTransform3D: CATransform3DMakeAffineTransform(start))
        travel.toValue = NSValue(caTransform3D: CATransform3DIdentity)
        travel.duration = span
        travel.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 0.62, 0.25, 1)
        group.animations = [alpha, travel]
      }
      group.duration = span
      bitmap.layer.add(group, forKey: animationKey)
      #if DEBUG && targetEnvironment(simulator)
      if GalleryMotionFixture.traceReading {
        let event = depth ? "near" : onward ? "sweep" : "develop"
        GalleryMotionFixture.note(event, id: id, x: depth ? Double(scale) : Double(dx))
        for t in [0.045, 0.105, 0.164, 0.285, 0.44] {
          DispatchQueue.main.asyncAfter(deadline: .now() + t) { [weak self] in
            guard let self, self.artworkID == id, let layer = self.bitmap.layer.presentation(),
                  layer.contents != nil, !self.bitmap.isHidden, self.direction != 0 else { return }
            GalleryMotionFixture.note(event + "Scale", id: id, x: Double(layer.transform.m11))
            GalleryMotionFixture.note(event + "Y", id: id, x: Double(layer.transform.m42))
            GalleryMotionFixture.note(event + "X", id: id, x: Double(layer.transform.m41))
            GalleryMotionFixture.note(event + "Alpha", id: id, x: Double(layer.opacity))
          }
        }
      }
      #endif
    }

    private func revealIfReady() {
      guard let id = artworkID, let queue = arrivalQueue, bitmap.image != nil else { return }
      let entering = !presented && window != nil && direction != 0 && bounds.width > 0 && bounds.height > 0
      if entering {
        presented = true
        hasPainted = true
        queue.didDisplay(id)
      }
      guard queue.contains(id) else {
        // A navigation transition may snapshot a detached source with a
        // zero reported side. Preserve the last settled bitmap until a real
        // viewport edge (or a new work) owns this plane. Do not unhide a
        // prefetch or arm another entrance on a stationary return.
        if !presented && entry != .steady && hasPainted {
          if window == nil || bounds.isEmpty { return }
          if let scroll = scrollingSurface {
            let overlap = convert(bounds, to: scroll).intersection(scroll.bounds)
            bitmap.isHidden = overlap.isNull || overlap.width <= 0 || overlap.height < min(18, bounds.height)
          } else {
            bitmap.isHidden = false
          }
        } else {
          bitmap.isHidden = !presented && entry != .steady
        }
        if entering, flyingHolder == nil, preparingID == nil, surface?.waiting != true,
           transfer?.landed != false, let entry {
          unfold(entry, id: id)
        }
        if flyingHolder == nil && preparingID == nil { surface?.settleAfterLayout() }
        if let transfer, !transfer.landed, bitmap.layer.animation(forKey: animationKey) == nil {
          DispatchQueue.main.async { [weak transfer] in transfer?.settle() }
        }
        return
      }
      // Hide before the very first frame; never flash the destination image
      // and then rewind it. A prefetch is not an appearance.
      guard window != nil, direction != 0, bounds.width > 0, bounds.height > 0 else {
        bitmap.isHidden = true
        return
      }
      bitmap.isHidden = false
      guard let cue = queue.take(id, visible: true, reduceMotion: reduceMotion) else {
        surface?.settleAfterLayout()
        #if DEBUG && targetEnvironment(simulator)
        GalleryMotionFixture.note("still", id: id)
        #endif
        if let transfer {
          DispatchQueue.main.async { [weak transfer] in transfer?.settle() }
        }
        return
      }

      if let source = cue.sourceID {
        prepareBloom(cue, sourceID: source, id: id)
        return
      }
      surface?.settleAfterLayout()
      if let transfer, !transfer.landed {
        #if DEBUG && targetEnvironment(simulator)
        GalleryMotionFixture.note("enter", id: id, x: Double(direction) * min(46, bounds.width * 0.21))
        #endif
        exchange(transfer, id: id)
        return
      }
      let x = Double(direction) * cue.travel(width: bounds.width)
      let shift = CABasicAnimation(keyPath: "transform.translation.x")
      shift.fromValue = x
      shift.toValue = 0
      shift.timingFunction = CAMediaTimingFunction(controlPoints: 0.18, 0.78, 0.2, 1)
      shift.duration = cue.duration
      let opacity = CABasicAnimation(keyPath: "opacity")
      opacity.fromValue = 0
      opacity.toValue = 1
      opacity.duration = cue.duration * 0.58
      opacity.timingFunction = CAMediaTimingFunction(name: .easeOut)

      let entrance = CAAnimationGroup()
      let lift = CABasicAnimation(keyPath: "transform.translation.y")
      lift.fromValue = min(22, bounds.height * 0.12)
      lift.toValue = 0
      lift.duration = shift.duration
      lift.timingFunction = shift.timingFunction
      entrance.animations = cue.isPage || entry == .onward ? [shift, lift, opacity] : [shift, opacity]
      entrance.duration = cue.duration
      entrance.beginTime = bitmap.layer.convertTime(CACurrentMediaTime(), from: nil) + cue.delay
      entrance.fillMode = .backwards
      bitmap.layer.add(entrance, forKey: animationKey)
      #if DEBUG && targetEnvironment(simulator)
      GalleryMotionFixture.note(cue.isPage ? "page" : "enter", id: id, x: x)
      if GalleryMotionFixture.enabled {
        for t in [0.08, 0.18, 0.30] {
          DispatchQueue.main.asyncAfter(deadline: .now() + cue.delay + t) { [weak self] in
            guard let self, self.artworkID == id, let layer = self.bitmap.layer.presentation(),
                  layer.contents != nil, layer.opacity > 0, !self.bitmap.isHidden else { return }
            GalleryMotionFixture.note("pixels", id: id, x: layer.transform.m41)
          }
        }
      }
      #endif
    }
  }
}

private struct ZoomableArtwork: UIViewRepresentable {
  let image: UIImage
  let label: String

  func makeUIView(context: Context) -> ArtworkScrollView {
    ArtworkScrollView(frame: .zero)
  }

  func updateUIView(_ view: ArtworkScrollView, context: Context) {
    view.display(image, label: label)
  }
}

private final class ArtworkScrollView: UIScrollView, UIScrollViewDelegate {
  private let artwork = UIImageView()
  private var layoutSize: CGSize = .zero

  override init(frame: CGRect) {
    super.init(frame: frame)
    delegate = self
    backgroundColor = .black
    contentInsetAdjustmentBehavior = .never
    maximumZoomScale = 4
    showsHorizontalScrollIndicator = false
    showsVerticalScrollIndicator = false
    panGestureRecognizer.isEnabled = false
    artwork.contentMode = .scaleAspectFit
    artwork.isAccessibilityElement = true
    artwork.accessibilityTraits = .image
    addSubview(artwork)

    let doubleTap = UITapGestureRecognizer(target: self, action: #selector(toggleZoom(_:)))
    doubleTap.numberOfTapsRequired = 2
    addGestureRecognizer(doubleTap)
  }

  required init?(coder: NSCoder) { return nil }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.size != layoutSize else { return }
    layoutSize = bounds.size
    setZoomScale(1, animated: false)
    artwork.frame = CGRect(origin: .zero, size: layoutSize)
    contentSize = layoutSize
  }

  func display(_ image: UIImage, label: String) {
    artwork.accessibilityLabel = label
    guard artwork.image !== image else { return }
    setZoomScale(1, animated: false)
    artwork.image = image
  }

  func viewForZooming(in scrollView: UIScrollView) -> UIView? { artwork }

  func scrollViewDidZoom(_ scrollView: UIScrollView) {
    let canPan = zoomScale > 1.01
    if panGestureRecognizer.isEnabled != canPan {
      panGestureRecognizer.isEnabled = canPan
    }
  }

  @objc private func toggleZoom(_ tap: UITapGestureRecognizer) {
    if zoomScale > 1.01 {
      setZoomScale(1, animated: true)
    } else {
      let center = tap.location(in: artwork)
      let size = CGSize(width: bounds.width / 2, height: bounds.height / 2)
      let origin = CGPoint(x: center.x - size.width / 2, y: center.y - size.height / 2)
      zoom(to: CGRect(origin: origin, size: size), animated: true)
    }
  }
}
