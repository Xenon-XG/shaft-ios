#if DEBUG && targetEnvironment(simulator)
import Foundation
import UIKit

/// Local HTTP responses, not a second UI. The UI test still uses the normal
/// PixivClient decoder, feed, cache, ImageIO downsampler, grid and touch routes.
/// Never built into an iPhone binary, and never forwards a request to a server.
public actor GalleryMotionFixture {
  private static let normal = ProcessInfo.processInfo.arguments.contains("--gallery-motion")
  public static let reduceMotion = ProcessInfo.processInfo.arguments.contains("--gallery-motion-reduced")
  public static let bookmark = ProcessInfo.processInfo.arguments.contains("--gallery-bookmark")
  private static let slowCover = bookmark && ProcessInfo.processInfo.arguments.contains("--delayed-related")
  private static let surface = bookmark && ProcessInfo.processInfo.arguments.contains("--gallery-surface")
  public static let lifecycleScenario: String? = [
    "off", "lock", "inflight", "account", "tab", "quiettab", "latetab",
    "autocache", "readcache", "samecache", "scrollcache", "failcache", "edges", "quietedges"
  ].first {
    ProcessInfo.processInfo.arguments.contains("--gallery-lifecycle-\($0)")
  }
  public static let traceReading = ratedMotion || (lifecycleScenario.map {
    ["autocache", "readcache", "samecache", "scrollcache", "failcache", "edges", "quietedges"].contains($0)
  } ?? false)
  private nonisolated(unsafe) static var inspectedSnapshot = false
  private nonisolated(unsafe) static var blankInViewport = Set<Int64>()
  public static let ratedMotion = ProcessInfo.processInfo.arguments.contains("--gallery-rated-motion")
  public static let searchRunway = ProcessInfo.processInfo.arguments.contains("--gallery-search-runway")
  public static let searchRunwayBaseline = searchRunway &&
    ProcessInfo.processInfo.arguments.contains("--search-runway-off")
  static let searchRunwayGated = searchRunway &&
    ProcessInfo.processInfo.arguments.contains("--search-runway-gated")
  static let searchRunwayStale = searchRunway &&
    ProcessInfo.processInfo.arguments.contains("--search-runway-stale")
  public static let rated = searchRunway || ratedMotion || ProcessInfo.processInfo.arguments.contains("--gallery-rated")
  public static let enabled = normal || reduceMotion || bookmark || rated || lifecycleScenario != nil
  private static let history = bookmark && ProcessInfo.processInfo.arguments.contains("--related-history")
  private var saved = Set<Int>()
  private static let lock = NSLock()
  private var firstPages = 0
  private var lifecyclePages: [String: Int] = [:]
  private nonisolated(unsafe) static var lifecycleRelocked = false
  private let namespace = UUID().uuidString

  public static func client() -> PixivClient {
    let fixture = GalleryMotionFixture()
    return PixivClient(transport: { try await fixture.response($0) })
  }

  public static func noteLifecycleBackground() {
    guard lifecycleScenario != nil else { return }
    lock.withLock { lifecycleRelocked = true }
    note("background", id: 0)
  }

  public static func lifecycleSnapshot() async -> [Artwork] {
    let client = PixivClient(transport: { request in
      guard let url = request.url,
            let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
      else { throw PixivError.invalidURL }
      let count = lifecycleScenario == "scrollcache" || lifecycleScenario == "samecache" ? 16 : 6
      let items = Self.works(37..<(37 + count), namespace: "cached-" + UUID().uuidString, favorites: [])
      return (try JSONSerialization.data(withJSONObject: ["illusts": items]), response)
    })
    let items = (try? await client.feed(.recommendations))?.items ?? []
    guard let key = ArtworkFeed.recommendations.snapshotKey(accountID: nil) else { return [] }
    let repository = FeedSnapshots(directory: URL.cachesDirectory.appending(
      path: "SyntheticFeedSnapshots", directoryHint: .isDirectory))
    await repository.save(items, for: key)
    let loaded: [Artwork] = await repository.load(for: key)
    note("snapshot", id: Int64(loaded.count))
    return loaded
  }

  public static func note(_ stage: String, id: Int64, x: Double = 0) {
    guard enabled else { return }
    lock.withLock {
      if stage == "readingCache" { inspectedSnapshot = true }
      if stage == "waitingVisible" { blankInViewport.insert(id) }
      let mode = searchRunway ? searchRunwayBaseline ? "search-baseline"
        : searchRunwayGated ? "search-gated" : searchRunwayStale ? "search-stale" : "search-ahead"
        : lifecycleScenario.map { "lifecycle-\($0)" }
        ?? (surface ? "surface" : history ? "history" : slowCover ? "slow" : bookmark && reduceMotion ? "quiet"
          : bookmark ? "bookmark" : reduceMotion ? "reduced" : ratedMotion ? "rated-motion" : "normal")
      let file = URL.cachesDirectory.appending(path: "gallery-\(mode).tsv")
      let line = "\(ProcessInfo.processInfo.systemUptime)\t\(stage)\t\(id)\t\(x)\n"
      if let output = try? FileHandle(forWritingTo: file) {
        defer { try? output.close() }
        _ = try? output.seekToEnd()
        try? output.write(contentsOf: Data(line.utf8))
      } else {
        try? Data(line.utf8).write(to: file)
      }
    }
  }

  private func response(_ request: URLRequest) async throws -> (Data, URLResponse) {
    guard let url = request.url,
          let http = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)
    else { throw PixivError.invalidURL }
    if url.host == "i.pximg.net", let id = Int64(url.deletingPathExtension().lastPathComponent) {
      Self.note("fetch", id: id)
      if url.path.contains("/full/") {
        Self.note("detailRequest", id: id)
        try await Task.sleep(for: .milliseconds(3300))
        let bytes = await Self.postcard(Int(id))
        Self.note("detailResponse", id: id)
        return (bytes, http)
      }
      if Self.searchRunway {
        let delay = id == 201 ? 1100 : id == 202 ? 1450 : id >= 200 ? 320 : 120
        try await Task.sleep(for: .milliseconds(delay))
      } else if Self.ratedMotion, [51, 52].contains(id) {
        // Ninth and tenth covers are outside the one-shot first wave.
        for _ in 0..<450 {
          if Self.lock.withLock({ Self.blankInViewport.contains(id) }) { break }
          try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(id == 51 ? 820 : 1200))
      } else if Self.traceReading && id >= 37 && !Self.ratedMotion {
        return (await Self.postcard(Int(id)), http)
      }
      // Force the old metadata-triggered animation to have ended first.
      if Self.lifecycleScenario == "edges", [9, 10].contains(id) {
        // The normal preload path can start well below the fold. Hold the
        // bytes until the slot has genuinely crossed into the viewport.
        for _ in 0..<450 {
          if Self.lock.withLock({ Self.blankInViewport.contains(id) }) { break }
          try await Task.sleep(for: .milliseconds(100))
        }
        try await Task.sleep(for: .milliseconds(id == 9 ? 1180 : 1540))
      } else if Self.lifecycleScenario == "autocache" {
        try await Task.sleep(for: .milliseconds(id.isMultiple(of: 2) ? 1380 : 730))
      } else if Self.traceReading {
        try await Task.sleep(for: .milliseconds(200))
      } else if Self.surface && [26, 27].contains(id) {
        // Hold two neighbouring slots until the test releases the source
        // bookmark. This allows actual pixel and AX checks without racing a
        // simulator timer. One JPEG then succeeds, one deliberately fails.
        for _ in 0..<600 {
          if !saved.contains(1) { break }
          try await Task.sleep(for: .milliseconds(100))
        }
        if id == 27 {
          Self.note("invalid", id: id)
          return (Data([1, 2]), http)
        }
      } else if Self.lifecycleScenario == "latetab" && id == 26 {
        try await Task.sleep(for: .milliseconds(4600))
      } else if Self.lifecycleScenario == "latetab" && id == 27 {
        Self.note("invalid", id: id)
        return (Data([0, 1, 2]), http)
      } else if Self.lifecycleScenario == "tab" && id >= 25 {
        // The JSON has been delivered. Hold the actual two JPEGs for
        // different durations, including during the moving second pair.
        try await Task.sleep(for: .milliseconds(id.isMultiple(of: 2) ? 1540 : 940))
      } else if Self.surface && id == 25 {
        try await Task.sleep(for: .milliseconds(850))
      } else if Self.slowCover && id == 26 {
        // An independent, slow card must not hold up its first neighbour.
        do { try await Task.sleep(for: .seconds(9)) }
        catch {
          Self.note("cancelled", id: id)
          throw error
        }
      } else if Self.slowCover && id == 25 {
        try await Task.sleep(for: .milliseconds(900))
      } else {
        try await Task.sleep(for: .milliseconds(Self.bookmark ? 120 : 750 + Int(id % 4) * 65))
      }
      let bytes = await Self.postcard(Int(id))
      Self.note("bytes", id: id)
      return (bytes, http)
    }
    if Self.rated {
      guard url.host == "app-api.pixiv.net",
            request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-only"
      else { throw PixivError.authenticationRequired }
      let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
      let ids: [Int]
      var ratedNext: String?
      if Self.searchRunway && url.path == "/v1/search/illust" {
        let word = query.first(where: { $0.name == "word" })?.value
        let next = query.first(where: { $0.name == "offset" })?.value
        let known = word == "scenic runway" || word == "coastal runway"
        let index = next == nil ? 1 : next == "30" ? 2 : 3
        Self.note("searchNetwork", id: Int64(known ? index : 10), x: Self.searchRunwayGated ? 1 : 0)
        let ids: [Int]
        if !known {
          ids = [301, 302]
        } else if index == 1 {
          ids = Array(101...126)
        } else if index == 2 {
          do { try await Task.sleep(for: .milliseconds(Self.searchRunwayStale ? 40_000 : 1600)) }
          catch {
            Self.note("searchCancelled", id: Int64(index))
            throw error
          }
          ids = [125, 126] + Array(201...220)
        } else {
          ids = Array(251...272)
        }
        var runway: [String: Any] = ["illusts": Self.works(ids, namespace: namespace, favorites: []).map { item in
          var copy = item
          copy["x_restrict"] = Self.searchRunwayGated && known ? 1 : 0
          return copy
        }]
        if known, index < 3 {
          runway["next_url"] = "https://app-api.pixiv.net/v1/search/illust?word=\(word == "coastal runway" ? "coastal" : "scenic")%20runway&offset=\(index * 30)"
        }
        Self.note("searchBatch", id: Int64(known ? index : 10))
        return (try JSONSerialization.data(withJSONObject: runway), http)
      }
      switch url.path {
      case "/v1/illust/recommended": ids = [16, 17]
      case "/v1/search/illust":
        let word = query.first(where: { $0.name == "word" })?.value
        if word == "late scenery", !query.contains(where: { $0.name == "offset" }) {
          ids = [17, 27]
          ratedNext = "https://app-api.pixiv.net/v1/search/illust?word=late%20scenery&offset=30"
        } else if word == "late scenery" {
          ids = [18, 26]
        } else {
          ids = [17, 18, 26, 27]
        }
      case "/v1/illust/ranking":
        guard query.first(where: { $0.name == "mode" })?.value == "day_r18"
        else { throw PixivError.invalidURL }
        ids = Self.ratedMotion ? Array(43...64) : [18, 26]
      case "/v1/illust/detail":
        guard let raw = query.first(where: { $0.name == "illust_id" })?.value,
              let id = Int(raw),
              [17, 18, 26].contains(id) || (Self.ratedMotion && (43...64).contains(id))
        else { throw PixivError.invalidURL }
        ids = [id]
      default: throw PixivError.invalidURL
      }
      let works = zip(ids, Self.works(ids, namespace: namespace, favorites: [])).map { pair in
        var work = pair.1
        work["x_restrict"] = ([18, 26].contains(pair.0) || pair.0 >= 43) ? 1 : pair.0 == 27 ? 2 : 0
        return work
      }
      if url.path == "/v1/illust/detail", let work = works.first {
        return (try JSONSerialization.data(withJSONObject: ["illust": work]), http)
      }
      var result: [String: Any] = ["illusts": works]
      if let ratedNext { result["next_url"] = ratedNext }
      return (try JSONSerialization.data(withJSONObject: result), http)
    }
    let ids: [Int]
    let paged = url.query == "page=2"
    if let scenario = Self.lifecycleScenario {
      if paged, scenario == "samecache" || scenario == "scrollcache", url.path == "/v1/walkthrough/illusts" {
        Self.note("continuation", id: 53)
        let tail = Self.works(53...61, namespace: namespace, favorites: [])
        return (try JSONSerialization.data(withJSONObject: ["illusts": tail]), http)
      }
      guard !paged, url.path == "/v1/walkthrough/illusts" || url.path == "/v1/illust/recommended"
      else { throw PixivError.invalidURL }
      let account: Int64 = url.path == "/v1/illust/recommended" ? 700000000047 : 0
      let request = lifecyclePages[url.path, default: 0] + 1
      lifecyclePages[url.path] = request
      Self.note("homeRequest", id: account, x: Double(request))
      do {
        if scenario == "inflight", request == 1 {
          // Force the transport to be alive when XCTest backgrounds the app.
          for _ in 0..<160 {
            if Self.lock.withLock({ Self.lifecycleRelocked }) { break }
            try await Task.sleep(for: .milliseconds(100))
          }
        }
        if request == 1 && ["readcache", "samecache", "scrollcache"].contains(scenario) {
          // Have the real first request complete under a finger or while
          // detail is active, independent of how long the runner took to boot.
          for _ in 0..<400 {
            if Self.lock.withLock({ Self.inspectedSnapshot }) { break }
            try await Task.sleep(for: .milliseconds(100))
          }
          try await Task.sleep(for: .milliseconds(1100))
        } else if request == 1 && ["autocache", "failcache"].contains(scenario) {
          try await Task.sleep(for: .milliseconds(5400))
        } else if scenario == "quiettab" && request == 2 {
          try await Task.sleep(for: .milliseconds(5800))
        } else if scenario == "tab" && request > 1 {
          // Leave enough wall time to see the progress state on a busy
          // simulator. A fourth request fails without removing retained art.
          try await Task.sleep(for: .milliseconds(request == 2 ? 6200 : request == 3 ? 3500 : 1250))
        } else {
          try await Task.sleep(for: .milliseconds(scenario == "lock" && request == 1 ? 2600 : 600))
        }
      } catch {
        Self.note("homeCancelled", id: account, x: Double(request))
        throw error
      }
      if scenario == "failcache" && request == 1 {
        Self.note("cacheFailure", id: 1)
        throw PixivError.unexpectedResponse
      }
      if scenario == "tab" && request == 4 {
        Self.note("tabFailure", id: account, x: Double(request))
        throw PixivError.unexpectedResponse
      }
      Self.note("homeResponse", id: account, x: Double(request))
      if scenario == "edges" || scenario == "quietedges" {
        ids = Array(1...30)
      } else if scenario == "samecache" {
        ids = Array(37...52)
      } else if scenario.hasSuffix("cache") {
        ids = Array(25...36)
      } else if scenario == "latetab" {
        ids = request == 1 ? Array(1...12) : [25,26,27] + Array(4...12)
      } else if scenario == "tab" || scenario == "quiettab" {
        let lead = request == 1 ? 1 : 25 + (request - 2) * 2
        // The first pair changes only the two lead works. A second
        // physical pair during return changes a full visible wave,
        // including differently proportioned lower covers. Pull replaces
        // the leading pair again; the middle four must not replay.
        let middle = scenario == "tab" && request >= 3 ? Array(37...40) : Array(3...6)
        ids = [lead, lead + 1] + middle + Array(7...24)
      } else {
        ids = scenario == "account" && account == 0 ? Array(15...24)
          : request == 1 ? Array(1...12) : [13, 14] + Array(3...12)
      }
    } else if Self.bookmark {
      switch url.path {
      case "/v1/illust/recommended":
        if Self.history {
          if paged {
            // The lazy footer may prefetch before the user touches the heart.
            // Return page 2 only after that insertion, including one of its
            // IDs to exercise real-time deduplication of concurrent responses.
            for _ in 0..<300 {
              if saved.contains(1) { break }
              try await Task.sleep(for: .milliseconds(100))
            }
            try await Task.sleep(for: .milliseconds(900))
            Self.note("append", id: 2)
            ids = [6, 25] + Array(15...24)
          } else {
            firstPages += 1
            if firstPages == 2 {
              Self.note("refreshFailed", id: 2)
              throw PixivError.unexpectedResponse
            }
            Self.note("batch", id: Int64(firstPages))
            ids = firstPages == 1 ? Array(1...6) : [13, 14, 3, 4, 5, 6]
          }
        } else {
          ids = Array(1...12)
        }
      case "/v2/illust/bookmark/add", "/v1/illust/bookmark/delete":
        let form = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
        guard request.httpMethod == "POST",
              let part = form.split(separator: "&").first(where: { $0.hasPrefix("illust_id=") }),
              let source = Int(part.dropFirst("illust_id=".count)), [1, 2, 6, 25].contains(source)
        else { throw PixivError.unexpectedResponse }
        try await Task.sleep(for: .milliseconds(300))
        let adding = url.path.hasSuffix("/add")
        if adding { saved.insert(source) } else { saved.remove(source) }
        Self.note(adding ? "added" : "removed", id: Int64(source))
        return (Data("{}".utf8), http)
      case "/v1/illust/detail":
        guard let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
          .first(where: { $0.name == "illust_id" })?.value, id == "25"
        else { throw PixivError.unexpectedResponse }
        ids = [25]
      case "/v2/illust/related":
        guard let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
          .first(where: { $0.name == "illust_id" })?.value,
          let source = Int(id), saved.contains(source) else { throw PixivError.unexpectedResponse }
        Self.note("related", id: Int64(source))
        if Self.surface {
          ids = [25, 26, 27]
        } else if Self.slowCover {
          ids = [source, 25, 26]
        } else if source == 1 {
          ids = [25, 26, 27, 28, 29, 30]
        } else {
          ids = [31, 32, 33, 34, 35, 36]
        }
      default: throw PixivError.invalidURL
      }
    } else {
      guard url.path == "/v1/walkthrough/illusts" else { throw PixivError.invalidURL }
      if !paged { firstPages += 1 }
      Self.note(paged ? "append" : "batch", id: Int64(firstPages))
      ids = paged ? [12] + Array(15...24)
        : firstPages == 1 ? Array(1...12) : [13, 14] + Array(3...12)
    }
    let works = Self.works(ids, namespace: namespace, favorites: saved)
    if url.path == "/v1/illust/detail", var detail = works.first {
      detail["page_count"] = 1
      detail["meta_single_page"] = ["original_image_url": "https://i.pximg.net/fixture/\(namespace)/25.jpg"]
      return (try JSONSerialization.data(withJSONObject: ["illust": detail]), http)
    }
    var result: [String: Any] = ["illusts": works]
    if !paged && Self.history && firstPages == 1 {
      result["next_url"] = "https://app-api.pixiv.net/v1/illust/recommended?page=2"
    } else if !paged && !Self.bookmark && (Self.lifecycleScenario == nil || Self.lifecycleScenario == "samecache" || Self.lifecycleScenario == "scrollcache") {
      result["next_url"] = "https://app-api.pixiv.net/v1/walkthrough/illusts?page=2"
    }
    return (try JSONSerialization.data(withJSONObject: result), http)
  }

  private static func works(
    _ ids: some Sequence<Int>, namespace: String, favorites: Set<Int>
  ) -> [[String: Any]] {
    ids.map { id in
      let image = "https://i.pximg.net/fixture/\(namespace)/\(id).jpg"
      return ["id": id, "type": "illust", "title": titles[(id - 1) % titles.count],
              "is_bookmarked": favorites.contains(id),
              "user": ["id": 700, "name": "风景练习"], "x_restrict": 0,
              "image_urls": ["medium": image,
                              "large": traceReading ? "https://i.pximg.net/fixture/\(namespace)/full/\(id).jpg" : image],
              "width": 600, "height": height(id)]
    }
  }

  private static let titles = [
    "夏山", "暮色", "黎明", "霜降", "湖畔", "晚霞", "山谷", "浅滩",
    "风起", "远方", "绿洲", "星落", "日出", "春雪", "月下", "归航",
    "晴湖", "山背", "南风", "远岭", "残照", "露水", "岸边", "岛屿",
    "浮云", "橘海", "晨雾", "倒影", "原野", "叠山", "夜航", "暮山",
    "微光", "落日", "风语", "深谷",
  ]

  private static func height(_ id: Int) -> Int { [720, 520, 800, 590][(id - 1) % 4] }

  // Original static, strongly asymmetric images make actual lateral movement
  // measurable in a recording. No animation is generated by the fixture.
  @MainActor private static func postcard(_ id: Int) -> Data {
    let h = CGFloat(height(id))
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: 600, height: h), format: format)
    return renderer.jpegData(withCompressionQuality: 0.91) { canvas in
      let c = canvas.cgContext
      let palette: [[Int]] = [
        [0x08A6BA, 0xFEE9C3, 0xFFFADC, 0x349889, 0x166277, 0x0C364A],
        [0x423887, 0xFF9775, 0xFFE8AE, 0xBD5473, 0x704472, 0x25224D],
        [0xE97451, 0xFFDA94, 0xFFF9DE, 0xCD6147, 0x7D4548, 0x373148],
        [0x3C5D94, 0xC8F3EB, 0xF5FBE3, 0x75B4C1, 0x426B95, 0x183658],
        [0x6D40A2, 0xF9AFD4, 0xFCF1DC, 0xA5669B, 0x6B487F, 0x302344],
        [0x7CB397, 0xFFF4AA, 0xFCF6DD, 0x69A789, 0x3E737A, 0x203E55],
      ]
      let colors = palette[(id * 5 + id / 6) % palette.count].map { rgb -> CGColor in
        UIColor(red: CGFloat(rgb >> 16) / 255, green: CGFloat((rgb >> 8) & 255) / 255,
                blue: CGFloat(rgb & 255) / 255, alpha: 1).cgColor
      }
      if let sky = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(),
                              colors: [colors[0], colors[1]] as CFArray, locations: [0, 1]) {
        c.drawLinearGradient(sky, start: .zero, end: CGPoint(x: 0, y: h * 0.78),
                             options: .drawsAfterEndLocation)
      }
      let sunX = CGFloat(115 + (id * 163) % 370)
      c.setFillColor(colors[2])
      c.fillEllipse(in: CGRect(x: sunX - 85, y: h * 0.33 - 85, width: 170, height: 170))
      for layer in 0..<3 {
        c.setFillColor(colors[3 + layer])
        c.move(to: CGPoint(x: 0, y: h))
        for i in 0...36 {
          let x = CGFloat(i) * 600 / 36
          let t = CGFloat(id + layer * 7) + x / 72
          let rise = 0.48 + CGFloat(layer) * 0.16
          let y = h * (rise + sin(t) * 0.065 + sin(t * 2.1) * 0.043 + sin(t * 6) * 0.013)
          c.addLine(to: CGPoint(x: x, y: y))
        }
        c.addLine(to: CGPoint(x: 600, y: h))
        c.fillPath()
      }
      c.setStrokeColor(colors[5])
      c.setLineWidth(4)
      c.setLineCap(.round)
      for n in 0...2 {
        let x = 510 - sunX * 0.7 + CGFloat(n * 32)
        let y = h * 0.18 + CGFloat(n % 2 * 17)
        c.move(to: CGPoint(x: x - 11, y: y - 4))
        c.addLine(to: CGPoint(x: x, y: y + 3))
        c.addLine(to: CGPoint(x: x + 11, y: y - 5))
        c.strokePath()
      }
    }
  }
}
#endif
