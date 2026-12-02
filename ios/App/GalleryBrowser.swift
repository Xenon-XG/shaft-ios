import PixShaftCore
import SwiftUI

extension GalleryLayout {
  var title: String {
    switch self {
    case .masonry: "瀑布流"
    case .grid: "方格"
    case .justified: "齐行"
    case .single: "单列大图"
    }
  }

}

struct GalleryOptionsButton: View {
  @State private var showing = false

  var body: some View {
    Button {
      showing = true
    } label: {
      Label("作品布局", systemImage: "square.grid.2x2")
    }
    .accessibilityIdentifier("gallery.options")
    .sheet(isPresented: $showing) {
      NavigationStack {
        GalleryOptionsView()
          .toolbar {
            ToolbarItem(placement: .confirmationAction) {
              Button("完成") { showing = false }.accessibilityIdentifier("gallery.done")
            }
          }
      }
      .presentationDetents([.medium, .large])
      .presentationDragIndicator(.visible)
    }
  }
}

struct GalleryOptionsView: View {
  @Environment(AppPreferences.self) private var preferences

  var body: some View {
    @Bindable var preferences = preferences
    List {
      Section {
        ForEach(GalleryLayout.allCases, id: \.self) { layout in
          Button {
            preferences.galleryLayout = layout
          } label: {
            HStack {
              GalleryLayoutSample(layout: layout)
                .frame(width: 48, height: 30).foregroundStyle(.tint)
                .accessibilityHidden(true)
              Text(layout.title).foregroundStyle(.primary)
              Spacer()
              if preferences.galleryLayout == layout {
                Image(systemName: "checkmark").accessibilityHidden(true)
              }
            }
            .contentShape(Rectangle())
          }
          .accessibilityAddTraits(preferences.galleryLayout == layout ? [.isSelected] : [])
          .accessibilityIdentifier("gallery.mode.\(layout.rawValue)")
        }
      }
      if preferences.galleryLayout != .single {
        Section("手机每行列数") {
          Picker("手机每行列数", selection: $preferences.galleryColumns) {
            ForEach(2...4, id: \.self) { count in Text("\(count) 列").tag(count) }
          }
          .pickerStyle(.segmented)
        }
      }
    }
    .navigationTitle("作品布局")
    .navigationBarTitleDisplayMode(.inline)
  }
}

private struct GalleryLayoutSample: View {
  let layout: GalleryLayout

  var body: some View {
    Canvas { context, size in
      let rows: [CGRect]
      switch layout {
      case .masonry:
        rows = [CGRect(x: 0, y: 0, width: 0.5, height: 0.70), CGRect(x: 0.5, y: 0, width: 0.5, height: 0.35),
                CGRect(x: 0, y: 0.70, width: 0.5, height: 0.30), CGRect(x: 0.5, y: 0.35, width: 0.5, height: 0.65)]
      case .grid:
        rows = [CGRect(x: 0, y: 0, width: 0.5, height: 0.5), CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5),
                CGRect(x: 0, y: 0.5, width: 0.5, height: 0.5), CGRect(x: 0.5, y: 0.5, width: 0.5, height: 0.5)]
      case .justified:
        rows = [CGRect(x: 0, y: 0, width: 0.35, height: 0.5), CGRect(x: 0.35, y: 0, width: 0.65, height: 0.5),
                CGRect(x: 0, y: 0.5, width: 0.6, height: 0.5), CGRect(x: 0.6, y: 0.5, width: 0.4, height: 0.5)]
      case .single:
        rows = [CGRect(x: 0, y: 0, width: 1, height: 0.55), CGRect(x: 0, y: 0.55, width: 1, height: 0.45)]
      }
      for (index, row) in rows.enumerated() {
        let tile = row.applying(CGAffineTransform(scaleX: size.width, y: size.height)).insetBy(dx: 1, dy: 1)
        context.opacity = index.isMultiple(of: 2) ? 0.8 : 0.43
        context.fill(Path(roundedRect: tile, cornerRadius: 2), with: .foreground)
      }
    }
  }
}

struct ArtworkGrid: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.openWorkInSplitPane) private var openWork
  @Environment(AppPreferences.self) private var preferences
  @Environment(LibraryStore.self) private var library
  @ScaledMetric(relativeTo: .caption) private var captionHeight = 54.0
  let artworks: [Artwork]
  var ownBookmarks = false
  @State private var width = 0.0
  @State private var slideshow: ArtworkSlideshow.Playlist?
  @State private var batch: BatchWorkList?
  @State private var choosingLayout = false
  private let spacing = 8.0

  var body: some View {
    Group {
      if width > 0 {
        gallery
      } else {
        Color.clear.frame(height: 1)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.down) } action: { width = $0 }
    .fullScreenCover(item: $slideshow) { playlist in ArtworkSlideshow(playlist: playlist) }
    .sheet(item: $batch) { list in NavigationStack { BatchWorkSelectionView(list: list) } }
    .sheet(isPresented: $choosingLayout) {
      NavigationStack {
        GalleryOptionsView().toolbar {
          ToolbarItem(placement: .confirmationAction) { Button("完成") { choosingLayout = false } }
        }
      }
      .presentationDetents([.medium, .large])
    }
  }

  @ViewBuilder
  private var gallery: some View {
    let layout: GalleryLayout = typeSize.isAccessibilitySize ? .single : preferences.galleryLayout
    let count = GalleryLayout.columnCount(width: width, preferred: preferences.galleryColumns)
    let cardWidth = (width - Double(count - 1) * spacing) / Double(count)
    switch layout {
    case .single:
      LazyVStack(spacing: 16) {
        ForEach(artworks) { artwork in card(artwork, ratio: artwork.galleryRatio, square: false) }
      }
    case .grid:
      let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: spacing, alignment: .top), count: count)
      LazyVGrid(columns: columns, spacing: spacing) {
        ForEach(artworks) { artwork in card(artwork, ratio: 1, square: true) }
      }
    case .masonry:
      let columns = GalleryLayout.masonryColumns(
        ratios: artworks.map(\.galleryRatio), columns: count, cardWidth: cardWidth,
        captionHeight: captionHeight, spacing: spacing)
      HStack(alignment: .top, spacing: spacing) {
        ForEach(columns.indices, id: \.self) { column in
          LazyVStack(spacing: spacing) {
            ForEach(columns[column].map { artworks[$0] }) { artwork in
              card(artwork, ratio: artwork.galleryRatio, square: false)
            }
          }
          .frame(width: cardWidth)
        }
      }
    case .justified:
      let rows = GalleryLayout.justifiedRows(
        ratios: artworks.map(\.galleryRatio), width: width, idealHeight: cardWidth, spacing: spacing)
      LazyVStack(alignment: .leading, spacing: spacing) {
        ForEach(rows, id: \.indices.lowerBound) { row in
          HStack(alignment: .top, spacing: spacing) {
            ForEach(artworks[row.indices]) { artwork in
              card(artwork, ratio: artwork.galleryRatio, square: false)
                .frame(width: row.height * artwork.galleryRatio)
            }
          }
        }
      }
    }
  }

  private func card(_ artwork: Artwork, ratio: Double, square: Bool) -> some View {
    let label = ArtworkCard(artwork: artwork, ratio: ratio, square: square)
    return Group {
      if let openWork {
        Button { openWork(.artwork(artwork)) } label: { label }
      } else {
        NavigationLink(value: ArtworkRoute.artwork(artwork)) { label }
      }
    }
    .buttonStyle(.plain)
    .contextMenu {
      Button { library.toggle(artwork) } label: {
        Label(library.contains(artwork.id) ? "移出稍后再看" : "稍后再看", systemImage: "clock")
      }
      Button {
        batch = BatchWorkList(artworks: artworks, startingAt: artwork.id, ownBookmarks: ownBookmarks)
      } label: {
        Label("批量选择", systemImage: "checkmark.circle")
      }
      Menu {
        Button("从此作品开始") { slideshow = .init(artworks, startingAt: artwork.id, shuffled: false) }
        Button("随机放映") { slideshow = .init(artworks, startingAt: artwork.id, shuffled: true) }
      } label: {
        Label("幻灯片", systemImage: "play.rectangle")
      }
      Button { choosingLayout = true } label: { Label("作品布局", systemImage: "square.grid.2x2") }
      ShareLink(item: artwork.pixivURL)
    }
    .accessibilityIdentifier("artwork-\(artwork.id)")
  }
}

private struct ArtworkCard: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  let artwork: Artwork
  let ratio: Double
  let square: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Color.clear
        .aspectRatio(ratio, contentMode: .fit)
        .overlay {
          PixivImage(
            url: square ? artwork.thumbnail : artwork.uncroppedThumbnail ?? artwork.thumbnail,
            maxPixels: square ? 480 : 760, label: artwork.title, contentMode: .fill, cacheThumbnail: true)
        }
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(alignment: .topTrailing) {
          if artwork.pageCount > 1 || artwork.kind == .animation {
            Label(
              artwork.kind == .animation ? "动图" : String(artwork.pageCount),
              systemImage: artwork.kind == .animation ? "play.fill" : "square.on.square")
              .font(.caption2.bold()).foregroundStyle(.white)
              .padding(.horizontal, 6).padding(.vertical, 3)
              .background(.black.opacity(0.72), in: Capsule()).padding(6)
          }
        }
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(artwork.title).font(.subheadline.weight(.semibold))
          .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
        if !artwork.creator.isEmpty {
          Text(artwork.creator).font(.caption).foregroundStyle(ShaftTheme.muted).lineLimit(1)
        }
      }
      .padding(.horizontal, 2)
      .padding(.bottom, 6)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
    .accessibilityValue(artwork.pageCount > 1 ? "\(artwork.pageCount) 页" : "")
  }
}
