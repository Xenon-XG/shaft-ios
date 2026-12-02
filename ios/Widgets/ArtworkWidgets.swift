import ImageIO
import PixShaftCore
import SwiftUI
import UIKit
import WidgetKit

@main
struct PixShaftWidgets: WidgetBundle {
  var body: some Widget {
    RecommendedArtWidget()
    DailyRankWidget()
  }
}

private extension WidgetArtworkSource {
  var title: String { self == .rankings ? "插画日榜" : "公开推荐" }
  var icon: String { self == .rankings ? "chart.bar.fill" : "sparkles" }
}

private struct WidgetWork: Codable, Identifiable, Sendable {
  let id: Int64
  let title: String
  let creator: String
  let image: Data?
}

private struct ArtworkEntry: TimelineEntry, Codable, Sendable {
  let date: Date
  let works: [WidgetWork]
}

private struct ArtworkProvider: TimelineProvider {
  let source: WidgetArtworkSource

  private var cache: URL {
    URL.cachesDirectory.appending(path: "widget-\(source.rawValue).json")
  }

  func placeholder(in context: Context) -> ArtworkEntry {
    ArtworkEntry(date: .now, works: (1...3).map { WidgetWork(id: -Int64($0), title: "作品标题", creator: "", image: nil) })
  }

  func getSnapshot(in context: Context, completion: @escaping (ArtworkEntry) -> Void) {
    completion(cached() ?? (context.isPreview ? placeholder(in: context) : ArtworkEntry(date: .now, works: [])))
  }

  func getTimeline(in context: Context, completion: @escaping (Timeline<ArtworkEntry>) -> Void) {
    Task {
      let previous = cached()
      let entry: ArtworkEntry
      let interval: TimeInterval
      do {
        entry = try await withThrowingTaskGroup(of: ArtworkEntry.self) { tasks in
          tasks.addTask { try await refreshed(previous: previous) }
          tasks.addTask {
            try await Task.sleep(for: .seconds(15))
            throw URLError(.timedOut)
          }
          defer { tasks.cancelAll() }
          guard let result = try await tasks.next() else { throw PixivError.unavailable }
          return result
        }
        try? JSONEncoder().encode(entry).write(to: cache, options: .atomic)
        interval = source == .rankings ? 6 * 3600 : 2 * 3600
      } catch {
        entry = previous ?? ArtworkEntry(date: .now, works: [])
        interval = 30 * 60
      }
      completion(Timeline(entries: [entry], policy: .after(Date.now.addingTimeInterval(interval))))
    }
  }

  private func refreshed(previous: ArtworkEntry?) async throws -> ArtworkEntry {
    let client = PixivClient()
    let page = try await client.feed(source.feed)
    let works = await withTaskGroup(of: (Int, WidgetWork?).self) { tasks in
      for (index, candidate) in page.items.prefix(3).enumerated() {
        tasks.addTask {
          // The public ranking omits age and sensitivity fields. The detail parser checks both.
          if source == .rankings, (try? await client.artwork(id: candidate.id)) == nil { return (index, nil) }
          let previousImage = previous?.works.first { $0.id == candidate.id }?.image
          let image = await thumbnail(for: candidate, client: client) ?? previousImage
          return (index, WidgetWork(id: candidate.id, title: candidate.title, creator: candidate.creator, image: image))
        }
      }
      var results: [(Int, WidgetWork)] = []
      for await (index, work) in tasks {
        if let work { results.append((index, work)) }
      }
      return results.sorted { $0.0 < $1.0 }.map(\.1)
    }
    try Task.checkCancellation()
    guard !works.isEmpty else { throw PixivError.unavailable }
    return ArtworkEntry(date: .now, works: works)
  }

  private func cached() -> ArtworkEntry? {
    guard let data = try? Data(contentsOf: cache),
          let entry = try? JSONDecoder().decode(ArtworkEntry.self, from: data),
          entry.date > Date.now.addingTimeInterval(-7 * 86400) else { return nil }
    return entry
  }

  private func thumbnail(for artwork: Artwork, client: PixivClient) async -> Data? {
    guard let url = artwork.thumbnail,
          let bytes = try? await client.image(at: url),
          let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 400, kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    return UIImage(cgImage: image).jpegData(compressionQuality: 0.82)
  }
}

private struct RecommendedArtWidget: Widget {
  var body: some WidgetConfiguration { artworkWidget(.recommendations) }
}

private struct DailyRankWidget: Widget {
  var body: some WidgetConfiguration { artworkWidget(.rankings) }
}

@MainActor
private func artworkWidget(_ source: WidgetArtworkSource) -> some WidgetConfiguration {
  StaticConfiguration(kind: "org.pixshaft.ios.widget.\(source.rawValue)", provider: ArtworkProvider(source: source)) { entry in
      WidgetArtworkView(source: source, entry: entry)
        .containerBackground(ShaftTheme.background, for: .widget)
    }
    .configurationDisplayName(source.title)
    .description(source == .rankings ? "查看 Pixiv 公开插画日榜，轻点打开作品。" : "在主屏幕浏览 Pixiv 的全年龄访客推荐。")
    .supportedFamilies([.systemSmall, .systemMedium])
}

private struct WidgetArtworkView: View {
  @Environment(\.widgetFamily) private var family
  let source: WidgetArtworkSource
  let entry: ArtworkEntry

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 5) {
        Image(systemName: source.icon).foregroundStyle(ShaftTheme.accent).accessibilityHidden(true)
        Text(source.title).font(.caption.bold())
        Spacer(minLength: 2)
        if !entry.works.isEmpty {
          Text(entry.date, style: .date).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      if entry.works.isEmpty {
        VStack(alignment: .leading, spacing: 4) {
          Image(systemName: "photo.on.rectangle.angled").font(.title2).foregroundStyle(.secondary)
          Text("打开 PixShaft 浏览").font(.caption)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      } else if family == .systemSmall, let first = entry.works.first {
        card(first)
      } else {
        HStack(alignment: .top, spacing: 6) {
          ForEach(entry.works) { work in
            Link(destination: source.workURL(id: work.id)) { card(work) }
          }
        }
      }
    }
    .widgetURL(family == .systemSmall ? entry.works.first.map { source.workURL(id: $0.id) } ?? source.browseURL : source.browseURL)
    .redacted(reason: (entry.works.first?.id ?? 0) < 0 ? .placeholder : [])
  }

  private func card(_ work: WidgetWork) -> some View {
    VStack(alignment: .leading, spacing: 3) {
      GeometryReader { bounds in
        if let data = work.image, let image = UIImage(data: data) {
          Image(uiImage: image).resizable().scaledToFill()
            .frame(width: bounds.size.width, height: bounds.size.height).clipped()
        } else {
          RoundedRectangle(cornerRadius: 7).fill(.quaternary).overlay { Image(systemName: "photo") }
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 7))
      Text(work.title).font(.caption.weight(.semibold)).lineLimit(1)
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel([work.title, work.creator].filter { !$0.isEmpty }.joined(separator: "，"))
    .privacySensitive()
  }
}
