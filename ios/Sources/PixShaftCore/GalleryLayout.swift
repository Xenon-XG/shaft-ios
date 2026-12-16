import Foundation

public enum GalleryLayout: String, Codable, CaseIterable, Sendable {
  case masonry, grid, justified, single

  public static func columnCount(width: Double, preferred: Int) -> Int {
    let base = min(4, max(2, preferred))
    guard width.isFinite, width > 0 else { return 1 }
    let minimumWidth = (350 - Double(base - 1) * 8) / Double(base)
    let fit = Int((min(width, 4096) + 8) / (minimumWidth + 8))
    let readable = max(1, Int((min(width, 4096) + 8) / 84))
    return max(min(base, readable), fit)
  }

  public static func imageRatio(width: Int?, height: Int?) -> Double {
    guard let width, let height, width > 0, height > 0 else { return 1 }
    return min(2.4, max(0.55, Double(width) / Double(height)))
  }

  public static func masonryColumns(
    ratios: [Double], columns: Int, cardWidth: Double, captionHeight: Double, spacing: Double,
    keepingColumn: [Int: Int] = [:]
  ) -> [[Int]] {
    let count = max(1, columns)
    var heights = Array(repeating: 0.0, count: count)
    var indices = Array(repeating: [Int](), count: count)
    for (index, ratio) in ratios.enumerated() {
      // A mid-feed insertion is not a fresh layout. Keep each old work
      // on its own rail so its actual card can descend without swapping
      // columns. Only new cards choose the shortest available rail.
      let fixed: Int? = keepingColumn[index].flatMap { heights.indices.contains($0) ? $0 : nil }
      let column = fixed ?? heights.indices.min { heights[$0] < heights[$1] } ?? 0
      indices[column].append(index)
      heights[column] += cardWidth / ratio + captionHeight + spacing
    }
    return indices
  }

  public struct Row: Sendable {
    public let indices: Range<Int>
    public let height: Double
  }

  public static func justifiedRows(
    ratios: [Double], width: Double, idealHeight: Double, spacing: Double
  ) -> [Row] {
    guard width > 0, idealHeight > 0, !ratios.isEmpty else { return [] }
    var rows: [Row] = []
    var start = 0
    var sum = 0.0
    for (index, ratio) in ratios.enumerated() {
      let gaps = Double(index - start) * spacing
      let withNext = (width - gaps) / (sum + ratio)
      if index > start, withNext < idealHeight {
        let withoutNext = (width - gaps + spacing) / sum
        if withoutNext - idealHeight < idealHeight - withNext {
          rows.append(Row(indices: start..<index, height: withoutNext))
          start = index
          sum = 0
        }
      }
      sum += ratio
      let available = width - Double(index - start) * spacing
      let height = available / sum
      if height <= idealHeight || index == ratios.count - 1 {
        rows.append(Row(indices: start..<(index + 1), height: min(height, idealHeight)))
        start = index + 1
        sum = 0
      }
    }
    return rows
  }
}
