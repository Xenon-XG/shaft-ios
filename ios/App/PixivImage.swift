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
    ZStack {
      ShaftTheme.placeholder
      if let image {
        if allowsZoom {
          ZoomableArtwork(image: image, label: label)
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
      } else {
        ProgressView().accessibilityHidden(!showsRetry)
      }
    }
    .clipped()
    .task(id: LoadKey(url: url, localFile: localFile, downloadedCoverID: downloadedCoverID,
                      retry: retryCount, pixels: maxPixels, route: preferences.imageRoute)) {
      failed = false
      image = nil
      var preferredFile = localFile
      if preferredFile == nil, let downloadedCoverID {
        preferredFile = try? await downloads.files(for: downloadedCoverID).first
      }
      guard !Task.isCancelled else { return }
      if let preferredFile, let local = try? await ArtworkImageCache.shared.localImage(
        at: preferredFile, size: maxPixels, cacheThumbnail: cacheThumbnail)
      {
        if !Task.isCancelled { image = local }
        return
      }
      guard !Task.isCancelled else { return }
      guard let url else { failed = true; return }
      do {
        let loaded = try await ArtworkImageCache.shared.image(
          at: url, size: maxPixels, client: session.client, route: preferences.imageRoute, cacheThumbnail: cacheThumbnail
        )
        try Task.checkCancellation()
        image = loaded
      } catch {
        if !Task.isCancelled { failed = true }
      }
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
