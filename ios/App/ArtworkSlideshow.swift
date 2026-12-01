import PixShaftCore
import SwiftUI
import UIKit

struct ArtworkSlideshow: View {
  struct Playlist: Identifiable {
    let id = UUID()
    let artworks: [Artwork]

    init(_ artworks: [Artwork], startingAt id: Int64, shuffled: Bool) {
      let start = artworks.firstIndex(where: { $0.id == id }) ?? artworks.startIndex
      let ordered = Array(artworks[start...] + artworks[..<start])
      self.artworks = shuffled ? Array(ordered.prefix(1)) + ordered.dropFirst().shuffled() : ordered
    }
  }

  @Environment(\.dismiss) private var dismiss
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.scenePhase) private var phase
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  @Environment(DownloadStore.self) private var downloads
  @AppStorage("slideshow.interval.v1") private var interval = 5.0
  let playlist: Playlist
  @State private var position = Position(work: 0, page: 0)
  @State private var shown: Rendered?
  @State private var sources: [Int64: [Source]] = [:]
  @State private var playing = true
  @State private var retry = 0
  @State private var failure: String?

  private enum Source {
    case local(URL)
    case remote(URL, fallback: URL?)
  }

  private struct Position: Hashable {
    let work: Int
    let page: Int
  }

  private struct Rendered {
    let position: Position
    let image: UIImage
    let title: String
    let page: Int
    let total: Int
  }

  private struct LoadKey: Hashable {
    let position: Position
    let route: PixivImageRoute
    let retry: Int
  }

  private struct TimerKey: Hashable {
    let position: Position
    let ready: Bool
    let interval: Double
  }

  private var canMove: Bool {
    if playlist.artworks.count > 1 { return true }
    guard let work = playlist.artworks.first else { return false }
    return (sources[work.id]?.count ?? work.pageCount) > 1
  }

  var body: some View {
    let key = LoadKey(position: position, route: preferences.imageRoute, retry: retry)
    let ready = playing && phase == .active && shown?.position == position && canMove
    ZStack {
      Color.black.ignoresSafeArea()
      if let shown {
        Image(uiImage: shown.image).resizable().scaledToFit()
          .id(shown.position)
          .transition(.opacity)
          .accessibilityLabel(shown.title)
      }
      if let failure {
        VStack(spacing: 12) {
          Text(failure).font(.subheadline).multilineTextAlignment(.center)
          Button("重试图片") {
            if playlist.artworks.indices.contains(position.work) {
              sources[playlist.artworks[position.work].id] = nil
            }
            retry += 1
          }
          .frame(minHeight: 44)
        }
        .padding(16)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(20)
      } else if shown?.position != position {
        ProgressView("加载图片…")
          .padding(14)
          .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14))
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .contentShape(Rectangle())
    .gesture(DragGesture(minimumDistance: 35).onEnded { value in
      guard abs(value.translation.width) > abs(value.translation.height) else { return }
      move(value.translation.width < 0 ? 1 : -1)
    })
    .safeAreaInset(edge: .top, spacing: 0) { header }
    .safeAreaInset(edge: .bottom, spacing: 0) { controls }
    .preferredColorScheme(.dark)
    .task(id: key) { await load(key) }
    .task(id: TimerKey(position: position, ready: ready, interval: interval)) {
      guard ready else { return }
      do {
        try await Task.sleep(for: .seconds(interval))
        try Task.checkCancellation()
        move(1)
      } catch {}
    }
  }

  private var header: some View {
    HStack(spacing: 14) {
      Button("关闭") { dismiss() }.frame(minHeight: 48)
      Spacer(minLength: 4)
      if let shown {
        Text(shown.title).lineLimit(1).font(.headline)
        if shown.total > 1 {
          Text("\(shown.page + 1) / \(shown.total)")
            .monospacedDigit().font(.caption).foregroundStyle(.secondary)
        }
      }
    }
    .padding(.horizontal, 16)
    .background(.black)
  }

  private var controls: some View {
    HStack(spacing: 20) {
      Button { move(-1) } label: { Image(systemName: "backward.end.fill") }
        .accessibilityLabel("上一张")
        .keyboardShortcut(.leftArrow, modifiers: [])
        .disabled(!canMove)
      Button { playing.toggle() } label: {
        Image(systemName: playing ? "pause.fill" : "play.fill")
      }
      .accessibilityLabel(playing ? "暂停幻灯片" : "播放幻灯片")
      .disabled(!canMove)
      Button { move(1) } label: { Image(systemName: "forward.end.fill") }
        .accessibilityLabel("下一张")
        .keyboardShortcut(.rightArrow, modifiers: [])
        .disabled(!canMove)
      Menu {
        Picker("停留时间", selection: $interval) {
          ForEach([3, 5, 8, 12], id: \.self) { seconds in
            Text("\(seconds) 秒").tag(Double(seconds))
          }
        }
      } label: {
        Label("停留时间", systemImage: "timer").labelStyle(.iconOnly)
      }
    }
    .font(.title3)
    .buttonStyle(SlideshowControlStyle())
    .frame(maxWidth: .infinity, minHeight: 56)
    .background(.black)
  }

  private func move(_ direction: Int) {
    guard canMove, playlist.artworks.indices.contains(position.work) else { return }
    let work = playlist.artworks[position.work]
    let total = sources[work.id]?.count ?? 1
    let page = min(position.page, total - 1)
    let nextPage = page + direction
    if (0..<total).contains(nextPage) {
      position = Position(work: position.work, page: nextPage)
    } else {
      let count = playlist.artworks.count
      let next = (position.work + direction + count) % count
      position = Position(work: next, page: direction > 0 ? 0 : .max)
    }
  }

  private func load(_ key: LoadKey) async {
    guard playlist.artworks.indices.contains(key.position.work) else { return }
    let work = playlist.artworks[key.position.work]
    failure = nil
    do {
      let available: [Source]
      if let cached = sources[work.id] {
        available = cached
      } else {
        available = try await slideSources(work)
        try Task.checkCancellation()
        sources[work.id] = available
      }
      guard !available.isEmpty else { throw PixivError.missingPages }
      let index = min(key.position.page, available.count - 1)
      let image = try await thumbnail(available[index], route: key.route)
      try Task.checkCancellation()
      let result = Rendered(
        position: key.position, image: image, title: work.title, page: index, total: available.count)
      withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.35)) { shown = result }
    } catch {
      if !Task.isCancelled {
        failure = error.localizedDescription
        playing = false
      }
    }
  }

  private func slideSources(_ work: Artwork) async throws -> [Source] {
    if let files = try? await downloads.files(for: work.id), !files.isEmpty {
      return files.map(Source.local)
    }
    if work.kind == .animation, let preview = work.pages.first?.image ?? work.thumbnail {
      return [.remote(preview, fallback: nil)]
    }
    let selected: Artwork
    if work.pages.isEmpty {
      selected = try await session.request { try await session.client.artwork(id: work.id, access: $0) }
    } else {
      selected = work
    }
    let pages = try await session.client.pages(for: selected)
    return pages.map { page in
      .remote(page.original ?? page.image, fallback: page.original == nil ? nil : page.image)
    }
  }

  private func thumbnail(_ source: Source, route: PixivImageRoute) async throws -> UIImage {
    let cache = ArtworkImageCache.shared
    switch source {
    case .local(let file):
      return try await cache.localImage(at: file, size: 2_048)
    case .remote(let url, let fallback):
      do {
        return try await cache.image(at: url, size: 2_048, client: session.client, route: route)
      } catch {
        try Task.checkCancellation()
        guard let fallback, fallback != url else { throw error }
        return try await cache.image(at: fallback, size: 2_048, client: session.client, route: route)
      }
    }
  }
}

private struct SlideshowControlStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .frame(width: 44, height: 44)
      .contentShape(Rectangle())
      .opacity(configuration.isPressed ? 0.6 : 1)
  }
}
