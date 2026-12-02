import Foundation

public struct WallpaperCrop: Hashable, Sendable {
  public var horizontal = 0.5
  public var vertical = 0.5
  public var zoom = 1.0

  public init() {}

  /// The portion of the upright source, measured in source pixels from its top-left corner.
  public func rect(image: CGSize, canvas: CGSize) -> CGRect {
    guard image.width > 0, image.height > 0, canvas.width > 0, canvas.height > 0 else { return .zero }
    let scale = max(canvas.width / image.width, canvas.height / image.height) * min(4, max(1, zoom))
    let width = min(image.width, canvas.width / scale)
    let height = min(image.height, canvas.height / scale)
    return CGRect(x: (image.width - width) * min(1, max(0, horizontal)),
                  y: (image.height - height) * min(1, max(0, vertical)), width: width, height: height)
  }

  public func dragging(_ distance: CGSize, image: CGSize, preview: CGSize) -> Self {
    let crop = rect(image: image, canvas: preview)
    guard crop.width > 0, crop.height > 0 else { return self }
    var result = self
    if image.width - crop.width > 0.01 {
      result.horizontal = min(1, max(0, horizontal - distance.width / preview.width * crop.width / (image.width - crop.width)))
    }
    if image.height - crop.height > 0.01 {
      result.vertical = min(1, max(0, vertical - distance.height / preview.height * crop.height / (image.height - crop.height)))
    }
    return result
  }
}
