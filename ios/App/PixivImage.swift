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

struct PixivImage: View {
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
  @Environment(\.galleryArrivals) private var arrivals
  @Environment(\.galleryCardSurface) private var cardSurface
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
    ZStack {
      ShaftTheme.placeholder
      if let image {
        if allowsZoom {
          ZoomableArtwork(image: image, label: label)
        } else if let id = galleryArtworkID, let arrivals {
          // Ordinary page loads animate the bitmap. New related works keep
          // all arrival chrome together until their complete cover lands.
          GalleryBitmap(image: image, id: id, queue: arrivals)
            .accessibilityLabel(label)
        } else {
          Image(uiImage: image)
            .resizable()
            .aspectRatio(contentMode: contentMode)
            .accessibilityLabel(label)
        }
      } else if failed || (url == nil && localFile == nil && downloadedCoverID == nil) {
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
    .clipped()
    .task(id: key) {
      // A tab or detail round trip can restart a .task without a new URL.
      if galleryArtworkID != nil, loadedKey == key, image != nil { return }
      failed = false
      loadedKey = nil
      image = nil
      var preferredFile = localFile
      if preferredFile == nil, let downloadedCoverID {
        preferredFile = try? await downloads.files(for: downloadedCoverID).first
      }
      guard !Task.isCancelled else { return }
      if let preferredFile, let local = try? await ArtworkImageCache.shared.localImage(
        at: preferredFile, size: maxPixels, cacheThumbnail: cacheThumbnail)
      {
        if !Task.isCancelled { loadedKey = key; image = local }
        return
      }
      guard !Task.isCancelled else { return }
      guard let url else {
        failed = true
        settleUnavailableSurface()
        return
      }
      do {
        let loaded = try await ArtworkImageCache.shared.image(
          at: url, size: maxPixels, client: session.client, route: preferences.imageRoute, cacheThumbnail: cacheThumbnail
        )
        try Task.checkCancellation()
        loadedKey = key
        image = loaded
      } catch {
        if !Task.isCancelled {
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

// Lazy stacks can decode a cell while it is still below the fold. Quantize
// geometry to three states; a scroll does not redraw every card every frame.
private struct GalleryBitmap: View {
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.galleryCardSurface) private var surface
  @Environment(\.galleryMakingRoom) private var makingRoom
  @State private var side = 0
  let image: UIImage
  let id: Int64
  let queue: ArtworkArrivalQueue

  var body: some View {
    #if DEBUG && targetEnvironment(simulator)
    let reduced = systemReduceMotion || GalleryMotionFixture.reduceMotion
    #else
    let reduced = systemReduceMotion
    #endif
    // Decode in parallel while the tracks open; consume neither the
    // entrance nor a temporary, still-changing destination rectangle.
    GalleryImagePlane(image: image, id: id, queue: queue, side: makingRoom ? 0 : side,
                      reduced: reduced, surface: surface)
      .onGeometryChange(for: Int.self) { proxy in
        guard let viewport = proxy.bounds(of: .scrollView) else { return 1 }
        let frame = CGRect(origin: .zero, size: proxy.size)
        let visible = frame.intersection(viewport)
        guard visible.width > 0, visible.height >= min(18, frame.height) else { return 0 }
        return frame.midX < viewport.midX ? -1 : 1
      } action: { side = $0 }
      .onDisappear { side = 0 }
  }
}

@MainActor
func galleryHasVisibleSource(_ id: Int64, in queue: ArtworkArrivalQueue) -> Bool {
  GalleryImagePlane.Plane.hasVisibleSource(id, in: queue)
}

private struct GalleryImagePlane: UIViewRepresentable {
  let image: UIImage
  let id: Int64
  let queue: ArtworkArrivalQueue
  let side: Int
  let reduced: Bool
  let surface: GalleryCardSurface?

  func makeUIView(context: Context) -> Plane { Plane(frame: .zero) }

  func updateUIView(_ view: Plane, context: Context) {
    view.display(image: image, id: id, queue: queue, side: side, reduced: reduced, surface: surface)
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
        finishArrival()
      } else {
        Self.displayed.add(self)
        revealIfReady()
      }
    }

    func display(image: UIImage, id: Int64, queue: ArtworkArrivalQueue, side: Int, reduced: Bool,
                 surface: GalleryCardSurface?) {
      if bitmap.image !== image || artworkID != id || arrivalQueue !== queue {
        finishArrival()
        bitmap.image = image
        artworkID = id
        arrivalQueue = queue
        #if DEBUG && targetEnvironment(simulator)
        GalleryMotionFixture.note("decoded", id: id)
        #endif
      }
      self.surface = surface
      direction = side
      reduceMotion = reduced
      if reduced || side == 0 { finishArrival() }
      revealIfReady()
    }

    // Resolve the source *at decode time*. A weak table holds neither images
    // nor cells and never mixes unrelated galleries, accounts or windows.
    private static let displayed = NSHashTable<Plane>.weakObjects()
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

    private func revealIfReady() {
      guard let id = artworkID, let queue = arrivalQueue, bitmap.image != nil else { return }
      guard queue.contains(id) else {
        bitmap.isHidden = false
        if flyingHolder == nil && preparingID == nil { surface?.settleAfterLayout() }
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
        return
      }

      if let source = cue.sourceID {
        prepareBloom(cue, sourceID: source, id: id)
        return
      }
      surface?.settleAfterLayout()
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
      entrance.animations = [shift, opacity]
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
