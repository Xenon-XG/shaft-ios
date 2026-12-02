import Foundation
import Testing
@testable import PixShaftCore

struct GalleryLayoutTests {
  @Test func columnsUseAvailablePaneWidthAndRespectDensity() {
    #expect(GalleryLayout.columnCount(width: 335, preferred: 2) == 2)
    #expect(GalleryLayout.columnCount(width: 335, preferred: 4) == 4)
    #expect(GalleryLayout.columnCount(width: 720, preferred: 2) == 4)
    #expect(GalleryLayout.columnCount(width: 140, preferred: 4) == 1)
    #expect(GalleryLayout.columnCount(width: 0, preferred: 3) == 1)
  }

  @Test func masonryBalancesPortraitsAndKeepsEarlierPlacementsWhenPaginating() {
    let ratios = [0.55, 2.0, 1.0, 1.6, 1.0]
    let columns = GalleryLayout.masonryColumns(
      ratios: ratios, columns: 2, cardWidth: 160, captionHeight: 54, spacing: 8)
    #expect(columns.flatMap { $0 }.sorted() == Array(ratios.indices))
    #expect(columns[1].starts(with: [1, 2]))
    let initial = GalleryLayout.masonryColumns(
      ratios: Array(ratios.prefix(3)), columns: 2, cardWidth: 160, captionHeight: 54, spacing: 8)
    #expect(zip(columns, initial).allSatisfy { $0.starts(with: $1) })
  }

  @Test func justifiedRowsFillSpaceAndKeepShortTailAtNaturalHeight() {
    let ratios = [1.6, 0.6, 0.55, 2.4, 1.0, 2.0, 0.55]
    let rows = GalleryLayout.justifiedRows(ratios: ratios, width: 340, idealHeight: 166, spacing: 8)
    #expect(rows.flatMap { $0.indices } == Array(ratios.indices))
    for row in rows.dropLast() {
      let width = ratios[row.indices].reduce(0, +) * row.height + Double(row.indices.count - 1) * 8
      #expect(abs(width - 340) < 0.001)
    }
    #expect((rows.last?.height ?? 0) <= 166)
    #expect(GalleryLayout.justifiedRows(ratios: [], width: 340, idealHeight: 166, spacing: 8).isEmpty)
  }

  @Test func feedAndSavedWorksPreserveDimensionsWithoutRequiringNewFields() throws {
    let decoder = JSONDecoder()
    let bytes = Data(#"{"id":"1","title":"A","url":"https://i.pximg.net/a.jpg","xRestrict":0,"width":600,"height":900}"#.utf8)
    let artwork = try #require(try decoder.decode(WebThumbnail.self, from: bytes).artwork)
    #expect(abs(artwork.galleryRatio - 2.0 / 3) < 0.00001)
    var old = try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(artwork)) as? [String: Any])
    old.removeValue(forKey: "coverWidth")
    old.removeValue(forKey: "coverHeight")
    let restored = try decoder.decode(Artwork.self, from: JSONSerialization.data(withJSONObject: old))
    #expect(restored.galleryRatio == 1)
    #expect(GalleryLayout.imageRatio(width: 1000, height: 1) == 2.4)
    #expect(GalleryLayout.imageRatio(width: 100, height: 0) == 1)
  }
}
