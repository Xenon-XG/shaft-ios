import Foundation
import Testing
@testable import PixShaftCore

@Test func wallpaperPreviewAndExportSelectTheSameSourcePixels() {
  let image = CGSize(width: 2400, height: 1600)
  let preview = CGSize(width: 160, height: 320)
  let export = CGSize(width: 1200, height: 2400)
  var crop = WallpaperCrop()
  #expect(crop.rect(image: image, canvas: preview) == CGRect(x: 800, y: 0, width: 800, height: 1600))
  crop = crop.dragging(CGSize(width: 32, height: 40), image: image, preview: preview)
  #expect(crop.rect(image: image, canvas: export) == CGRect(x: 640, y: 0, width: 800, height: 1600))
  crop.zoom = 2
  crop = crop.dragging(CGSize(width: -2000, height: -3000), image: image, preview: preview)
  #expect(crop.rect(image: image, canvas: preview) == CGRect(x: 2000, y: 800, width: 400, height: 800))
  #expect(crop.rect(image: image, canvas: preview) == crop.rect(image: image, canvas: export))
  #expect(crop.rect(image: image, canvas: .zero) == .zero)
}
