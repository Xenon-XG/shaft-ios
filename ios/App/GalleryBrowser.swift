import Observation
import PixShaftCore
import SwiftUI
import UIKit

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
        .labelStyle(.iconOnly)
        .frame(minWidth: 44, minHeight: 44)
    }
    .accessibilityIdentifier("gallery.options")
    .sheet(isPresented: $showing) { GalleryOptionsSheet() }
  }
}

private struct GalleryOptionsSheet: View {
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack {
      GalleryOptionsView()
        .toolbar {
          ToolbarItem(placement: .confirmationAction) {
            Button("完成", systemImage: "checkmark") { dismiss() }
              .labelStyle(.iconOnly)
              .accessibilityIdentifier("gallery.done")
          }
        }
    }
    .presentationDetents([.medium, .large])
    .presentationDragIndicator(.visible)
  }
}

struct GalleryOptionsView: View {
  @Environment(AppPreferences.self) private var preferences
  @Environment(\.dynamicTypeSize) private var typeSize

  var body: some View {
    @Bindable var preferences = preferences
    ScrollView {
      VStack(alignment: .leading, spacing: 20) {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 10),
                                 count: typeSize.isAccessibilitySize ? 1 : 2), spacing: 10) {
          ForEach(GalleryLayout.allCases, id: \.self) { layout in
            let selected = preferences.galleryLayout == layout
            Button {
              preferences.galleryLayout = layout
            } label: {
              VStack(alignment: .leading, spacing: 8) {
                GalleryLayoutSample(layout: layout)
                  .frame(height: 38).foregroundStyle(.tint)
                  .accessibilityHidden(true)
                HStack {
                  Text(layout.title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                  Spacer(minLength: 2)
                  if selected {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint).accessibilityHidden(true)
                  }
                }
              }
              .padding(12)
              .background(selected ? AnyShapeStyle(.tint.opacity(0.09)) : AnyShapeStyle(ShaftTheme.surface),
                          in: RoundedRectangle(cornerRadius: 14))
              .overlay {
                RoundedRectangle(cornerRadius: 14)
                  .strokeBorder(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(ShaftTheme.border),
                                lineWidth: selected ? 2 : 1)
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(layout.title)
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityIdentifier("gallery.mode.\(layout.rawValue)")
          }
        }
        if preferences.galleryLayout != .single {
          VStack(alignment: .leading, spacing: 8) {
            Text("手机每行列数").font(.headline)
            Picker("手机每行列数", selection: $preferences.galleryColumns) {
              ForEach(2...4, id: \.self) { count in Text("\(count) 列").tag(count) }
            }
            .pickerStyle(.segmented)
          }
        }
      }
      .padding(20).frame(maxWidth: 540).frame(maxWidth: .infinity)
    }
    .background(ShaftTheme.background)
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

// One short clock per insertion, not per thumbnail. It changes the space
// the new rows occupy, so the *existing real cards* (image, title, heart
// and their hit targets) travel down the column together. No snapshots.
@Observable @MainActor
private final class GalleryOpening: NSObject {
  private(set) var fraction: CGFloat = 0
  @ObservationIgnored private var began: CFTimeInterval?
  @ObservationIgnored private var previous: CFTimeInterval?
  @ObservationIgnored private var elapsed: CFTimeInterval = 0
  @ObservationIgnored private var clock: CADisplayLink?
  @ObservationIgnored private(set) var ended = false
  private let source: Int64

  init(source: Int64) {
    self.source = source
    super.init()
  }

  func begin() {
    guard clock == nil, !ended else { return }
    let link = CADisplayLink(target: self, selector: #selector(step(_:)))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
    clock = link
    link.add(to: .main, forMode: .common)
    #if DEBUG && targetEnvironment(simulator)
    if GalleryMotionFixture.bookmark { GalleryMotionFixture.note("opening", id: source) }
    #endif
  }

  @objc private func step(_ link: CADisplayLink) {
    let now = link.timestamp
    if began == nil { began = now }
    // A busy first layout should not steal the entire transition. On a
    // long interruption, however, settle rather than replay on resume.
    let dt = max(0, now - (previous ?? now))
    elapsed += min(dt, 1.0 / 15)
    previous = now
    let t = now - (began ?? now) > 0.94 ? 1 : min(1, elapsed / 0.42)
    fraction = CGFloat(t * t * (3 - 2 * t))
    if t >= 1 {
      ended = true
      link.invalidate()
      clock = nil
      #if DEBUG && targetEnvironment(simulator)
      if GalleryMotionFixture.bookmark { GalleryMotionFixture.note("opened", id: source) }
      #endif
    }
  }
}

private struct GallerySpaceKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  var galleryMakingRoom: Bool {
    get { self[GallerySpaceKey.self] }
    set { self[GallerySpaceKey.self] = newValue }
  }
}

// The cover and caption are always measured at their real width and full
// natural height. Only the slot's contribution to the parent stack changes.
// The gap is part of the same calculation: no instant 8pt jump per insertion.
private struct GallerySlotLayout: Layout {
  let fraction: CGFloat
  let spacing: CGFloat

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    guard let card = subviews.first else { return .zero }
    let size = card.sizeThatFits(.init(width: proposal.width, height: nil))
    return CGSize(width: size.width, height: max(0.34, (size.height + spacing) * fraction))
  }

  func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
    subviews.first?.place(at: bounds.origin, anchor: .topLeading,
                          proposal: .init(width: bounds.width, height: nil))
  }
}

private struct GallerySlot<Content: View>: View {
  let id: Int64
  let spacing: CGFloat
  let opening: GalleryOpening?
  let content: Content

  var body: some View {
    let fraction = opening?.fraction ?? 1
    GallerySlotLayout(fraction: fraction, spacing: spacing) {
      content.environment(\.galleryMakingRoom, fraction < 1)
    }
    #if DEBUG && targetEnvironment(simulator)
    .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { point in
      if GalleryMotionFixture.bookmark, [1,2,4,6,7,25,26,27].contains(id) {
        GalleryMotionFixture.note("rowX", id: id, x: Double(point.x))
        GalleryMotionFixture.note("rowY", id: id, x: Double(point.y))
      }
    }
    #endif
  }
}

@MainActor
private final class GalleryRails {
  struct Plan {
    let columns: [[Int]]
    let openings: [Int64: GalleryOpening]
  }

  private weak var queue: ArtworkArrivalQueue?
  private var count = 0
  private var tracks: [Int64: Int] = [:]
  private var openings: [Int64: GalleryOpening] = [:]

  func layout(_ works: [Artwork], columns: Int, width: Double, captionHeight: Double,
              spacing: Double, queue: ArtworkArrivalQueue?, related: Set<Int64>, animate: Bool,
              keepHomeTracks: Bool, replacements: [Int64: Int64]) -> Plan {
    // Shared works keep their tracks on a Home refresh. One taller new cover
    // shouldn't cause all unchanged rows underneath it to swap columns.
    let sameFeed = self.queue === queue && count == columns && (!related.isEmpty || keepHomeTracks)
    let prior = sameFeed ? tracks : [:]
    if !sameFeed || related.isEmpty || !animate { openings.removeAll() }
    else { openings = openings.filter { !$0.value.ended } }
    var fixed: [Int: Int] = [:]
    var waves: [Int64: GalleryOpening] = [:]
    for (index, work) in works.enumerated() {
      if let old = prior[work.id] {
        fixed[index] = old
      } else if let predecessor = replacements[work.id], let track = prior[predecessor] {
        fixed[index] = track
      } else if animate, related.contains(work.id), let queue,
                let source = queue.freshRelatedSource(for: work.id),
                prior[source] != nil, galleryHasVisibleSource(source, in: queue) {
        let wave = waves[source] ?? GalleryOpening(source: source)
        waves[source] = wave
        openings[work.id] = wave
      }
    }
    for wave in waves.values {
      DispatchQueue.main.async { [weak wave] in wave?.begin() }
    }
    let next = GalleryLayout.masonryColumns(
      ratios: works.map(\.galleryRatio), columns: columns, cardWidth: width,
      captionHeight: captionHeight, spacing: spacing, keepingColumn: fixed)
    tracks.removeAll(keepingCapacity: true)
    for (column, group) in next.enumerated() {
      for index in group { tracks[works[index].id] = column }
    }
    self.queue = queue
    self.count = columns
    return Plan(columns: next, openings: openings)
  }
}

// This reference belongs to ONE visible artwork in ONE grid. It never
// stores pixels in navigation state or a global cache until the actual tap.
final class GalleryLaunch: Hashable {
  let id: Int64
  @MainActor weak var cover: UIImage?
  @MainActor private(set) var selected: UIImage?
  init(id: Int64) { self.id = id }
  static func == (lhs: GalleryLaunch, rhs: GalleryLaunch) -> Bool { lhs === rhs }
  func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(self)) }

  @MainActor func capture() {
    selected = cover
    #if DEBUG && targetEnvironment(simulator)
    if GalleryMotionFixture.traceReading {
      GalleryMotionFixture.note("captured", id: id, x: Double(selected?.size.width ?? 0))
    }
    #endif
  }

  @MainActor func release() { selected = nil }
}

private struct GalleryLaunchKey: EnvironmentKey {
  static let defaultValue: GalleryLaunch? = nil
}

extension EnvironmentValues {
  var galleryLaunch: GalleryLaunch? {
    get { self[GalleryLaunchKey.self] }
    set { self[GalleryLaunchKey.self] = newValue }
  }
}

struct GalleryArtworkRoute: Hashable {
  let artwork: Artwork
  let launch: GalleryLaunch
  let namespace: Namespace.ID
  let account: UUID
  let policy: Int
}

private struct GalleryTile<Content: View>: View {
  @State private var launch: GalleryLaunch
  let build: (GalleryLaunch) -> Content

  init(id: Int64, @ViewBuilder build: @escaping (GalleryLaunch) -> Content) {
    _launch = State(initialValue: GalleryLaunch(id: id))
    self.build = build
  }

  var body: some View {
    build(launch).environment(\.galleryLaunch, launch)
  }
}

private struct GalleryZoomSource: ViewModifier {
  let id: Int64
  let namespace: Namespace.ID

  @ViewBuilder
  func body(content: Content) -> some View {
    if #available(iOS 18, *) {
      content.matchedTransitionSource(id: id, in: namespace)
    } else {
      content
    }
  }
}

struct GalleryArtworkDestination: View {
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let route: GalleryArtworkRoute
  @State private var preview: UIImage?

  init(route: GalleryArtworkRoute) {
    self.route = route
    _preview = State(initialValue: route.launch.selected)
  }

  private var quiet: Bool {
    #if DEBUG && targetEnvironment(simulator)
    reduceMotion || GalleryMotionFixture.reduceMotion
    #else
    reduceMotion
    #endif
  }

  @ViewBuilder var body: some View {
    if session.revision == route.account, preferences.filterRevision == route.policy {
      let detail = ArtworkDetailView(id: route.artwork.id, initial: route.artwork,
                                     transitionPreview: preview)
      if #available(iOS 18, *), !quiet, preview != nil {
        detail.navigationTransition(.zoom(sourceID: route.artwork.id, in: route.namespace))
          .onAppear { note("nativeZoom") }
      } else {
        detail.onAppear { note("standardPush") }
      }
    } else {
      ContentUnavailableView("当前内容范围已更改", systemImage: "photo")
    }
  }

  private func note(_ action: String) {
    route.launch.release()
    #if DEBUG && targetEnvironment(simulator)
    if GalleryMotionFixture.traceReading {
      GalleryMotionFixture.note(action, id: route.artwork.id,
                                x: Double(preview?.size.width ?? 0))
    }
    #endif
  }
}

// One non-publishing sample per grid. A scroll never forces SwiftUI to
// lay out or redraw every row. Geometry changes of a single bitmap only
// publish the three edge buckets, not every intermediate scroll position.
private struct GalleryScrollMeter: View {
  let queue: ArtworkArrivalQueue
  @State private var ruler = Ruler()
  private final class Ruler { var lastY: CGFloat? }

  var body: some View {
    Color.clear.allowsHitTesting(false).accessibilityHidden(true)
      .onGeometryChange(for: CGFloat.self) {
        $0.frame(in: .scrollView).minY.rounded(.toNearestOrAwayFromZero)
      } action: { y in
        defer { ruler.lastY = y }
        guard let previous = ruler.lastY else { return }
        queue.noteViewportTravel(Double(previous - y), at: CACurrentMediaTime())
      }
      .onDisappear { ruler.lastY = nil }
  }
}

struct ArtworkGrid: View {
  @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
  @Environment(\.relatedArtworkIDs) private var related
  @State private var rails = GalleryRails()
  @State private var localQueue = ArtworkArrivalQueue()
  @Namespace private var zoomNamespace
  private var canOpenSlots: Bool {
    #if DEBUG && targetEnvironment(simulator)
    !systemReduceMotion && !pureBrowsing && !GalleryMotionFixture.reduceMotion
    #else
    !systemReduceMotion && !pureBrowsing
    #endif
  }
  @Environment(\.galleryArrivals) private var arrivals
  @Environment(\.galleryRefreshHandoff) private var refreshCovers
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(\.colorScheme) private var scheme
  @Environment(SessionStore.self) private var session
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.galleryPureBrowsing) private var pureBrowsing
  @Environment(\.openWorkInSplitPane) private var openWork
  @Environment(AppPreferences.self) private var preferences
  @Environment(LibraryStore.self) private var library
  @Environment(DownloadStore.self) private var downloads
  @ScaledMetric(relativeTo: .caption) private var captionHeight = 54.0
  let artworks: [Artwork]
  var ownBookmarks = false
  var managesReadLater = false
  // A gated provider may reuse our masonry mathematics, never the normal
  // card, local cover, history, quick actions or navigation destinations.
  var restrictedCard: ((Artwork, Double, GalleryLaunch, Namespace.ID) -> AnyView)? = nil
  @State private var width = 0.0
  @State private var slideshow: ArtworkSlideshow.Playlist?
  @State private var batch: BatchWorkList?
  @State private var choosingLayout = false
  @State private var relatedArtwork: Artwork?
  @State private var showBookmarkLogin = false
  private let spacing = 8.0

  var body: some View {
    Group {
      if width > 0 {
        gallery
      } else {
        Color.clear.frame(height: 1)
      }
    }
    // Measure the parent proposal, not the old fixed-width masonry columns.
    // Without a zero minimum a full-bleed grid can keep its wider size when
    // the normal margins return or the split pane gets narrower.
    .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
    .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded(.down) } action: { newWidth in
      width = newWidth
      #if DEBUG && targetEnvironment(simulator)
      if GalleryMotionFixture.bookmark {
        GalleryMotionFixture.note("grid", id: 0, x: Double(newWidth))
      }
      #endif
    }
    .background {
      GalleryScrollMeter(queue: arrivals ?? localQueue)
    }
    .fullScreenCover(item: $slideshow) { playlist in ArtworkSlideshow(playlist: playlist) }
    .sheet(item: $batch) { list in
      NavigationStack { BatchWorkSelectionView(list: list, managesReadLater: managesReadLater) }
    }
    .sheet(isPresented: $choosingLayout) { GalleryOptionsSheet() }
    .sheet(item: $relatedArtwork) { artwork in
      AppNavigation(allowsSplitView: false) { GalleryRelatedWorks(artwork: artwork) }
    }
    .sheet(isPresented: $showBookmarkLogin) {
      AppNavigation(allowsSplitView: false) { AccountsView() }
    }
  }

  @ViewBuilder
  private var gallery: some View {
    let layout: GalleryLayout = typeSize.isAccessibilitySize ? .single
      : (pureBrowsing || restrictedCard != nil) ? .masonry : preferences.galleryLayout
    let downloaded: Set<Int64> = restrictedCard != nil ? [] :
      Set(downloads.downloads.lazy.filter { $0.status == .complete }.map(\.id))
    let count = GalleryLayout.columnCount(width: width, preferred: preferences.galleryColumns)
    let cardWidth = (width - Double(count - 1) * spacing) / Double(count)
    switch layout {
    case .single:
      flowingColumns(1, cardWidth: width, spacing: 16, downloaded: downloaded)
    case .grid:
      let columns = Array(repeating: GridItem(.flexible(minimum: 0), spacing: spacing, alignment: .top), count: count)
      LazyVGrid(columns: columns, spacing: spacing) {
        ForEach(artworks) { artwork in card(artwork, ratio: 1, square: true, downloaded: downloaded) }
      }
    case .masonry:
      flowingColumns(count, cardWidth: cardWidth, spacing: spacing, downloaded: downloaded)
    case .justified:
      let rows = GalleryLayout.justifiedRows(
        ratios: artworks.map(\.galleryRatio), width: width, idealHeight: cardWidth, spacing: spacing)
      LazyVStack(alignment: .leading, spacing: spacing) {
        ForEach(rows, id: \.indices.lowerBound) { row in
          HStack(alignment: .top, spacing: spacing) {
            ForEach(artworks[row.indices]) { artwork in
              card(artwork, ratio: artwork.galleryRatio, square: false, downloaded: downloaded)
                .frame(width: row.height * artwork.galleryRatio)
            }
          }
        }
      }
    }
  }

  private func flowingColumns(_ count: Int, cardWidth: Double, spacing: Double,
                              downloaded: Set<Int64>) -> some View {
    let plan = rails.layout(artworks, columns: count, width: cardWidth,
                            captionHeight: pureBrowsing ? 0 : captionHeight, spacing: spacing,
                            queue: arrivals, related: related, animate: canOpenSlots,
                            keepHomeTracks: refreshCovers?.keepsTracks(in: arrivals) == true,
                            replacements: refreshCovers?.priorTracks(in: arrivals) ?? [:])
    return HStack(alignment: .top, spacing: spacing) {
      ForEach(plan.columns.indices, id: \.self) { column in
        LazyVStack(spacing: 0) {
          ForEach(plan.columns[column].map { artworks[$0] }) { artwork in
            GallerySlot(
              id: artwork.id, spacing: spacing, opening: plan.openings[artwork.id],
              content: card(artwork, ratio: artwork.galleryRatio, square: false, downloaded: downloaded))
          }
        }
        .frame(width: cardWidth)
      }
    }
    .padding(.bottom, artworks.isEmpty ? 0 : -spacing)
  }

  @ViewBuilder
  private func card(_ artwork: Artwork, ratio: Double, square: Bool, downloaded: Set<Int64>) -> some View {
    if let restrictedCard {
      // Protected cards share only the viewport meter and transition geometry.
      // The callback owns the account gate and the short-lived decoded image.
      GalleryTile(id: artwork.id) { launch in
        restrictedCard(artwork, ratio, launch, zoomNamespace)
          .environment(\.galleryArrivals, arrivals ?? localQueue)
          .modifier(GalleryZoomSource(id: artwork.id, namespace: zoomNamespace))
      }
      .id(artwork.id)
    } else {
      GalleryTile(id: artwork.id) { launch in
        ordinaryCard(artwork, ratio: ratio, square: square, downloaded: downloaded,
                     launch: launch)
          .environment(\.galleryArrivals, arrivals ?? localQueue)
          .modifier(GalleryZoomSource(id: artwork.id, namespace: zoomNamespace))
      }
      .id(artwork.id)
    }
  }

  private func ordinaryCard(_ artwork: Artwork, ratio: Double, square: Bool, downloaded: Set<Int64>,
                            launch: GalleryLaunch) -> some View {
    let waiting = arrivals?.awaitsSurface(artwork.id) == true
    let surface = waiting ? GalleryCardSurface(
      artwork: artwork, showsCaption: !pureBrowsing, session: session,
      contrast: contrast, scheme: scheme) : nil
    let label = ArtworkCard(artwork: artwork, ratio: ratio, square: square,
                            downloaded: downloaded.contains(artwork.id), showsCaption: !pureBrowsing)
    return Group {
      if let openWork {
        Button { openWork(.artwork(artwork)) } label: { label }
      } else {
        NavigationLink(value: GalleryArtworkRoute(
          artwork: artwork, launch: launch, namespace: zoomNamespace,
          account: session.revision, policy: preferences.filterRevision)) { label }
      }
    }
    .buttonStyle(GalleryTapOrHold(willOpen: { if openWork == nil { launch.capture() } }) {
      Button { relatedArtwork = artwork } label: {
        Label("找相似作品", systemImage: "sparkles.rectangle.stack")
      }
      .accessibilityIdentifier("artwork.related.\(artwork.id)")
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
    })
    .accessibilityIdentifier("artwork-\(artwork.id)")
    .accessibilityAction(named: "找相似作品") { relatedArtwork = artwork }
    .overlay(alignment: .top) {
      if !pureBrowsing {
        Color.clear
          .aspectRatio(ratio, contentMode: .fit)
          // A very short landscape cover may need a few points of caption space
          // for the hit target; never place it over the preceding work.
          .frame(minHeight: 44, alignment: .top)
          .allowsHitTesting(false)
          .overlay(alignment: .bottomTrailing) {
            GalleryQuickBookmark(artwork: artwork, signIn: { showBookmarkLogin = true })
          }
      }
    }
    .modifier(GalleryCardGate(surface, picture: label,
                              transfer: refreshCovers?.tile(for: artwork.id, queue: arrivals)))
  }
}

// Let one native control arbitrate a short tap and a hold. A context-menu
// recognizer layered on top of a live NavigationLink can push detail as the
// menu opens. The separate heart is still outside this gesture target.
private struct GalleryTapOrHold<Actions: View>: PrimitiveButtonStyle {
  let willOpen: @MainActor () -> Void
  @ViewBuilder let actions: () -> Actions

  func makeBody(configuration: Configuration) -> some View {
    Menu {
      actions()
    } label: {
      configuration.label
    } primaryAction: {
      willOpen()
      configuration.trigger()
    }
    .menuIndicator(.hidden)
    .buttonStyle(.plain)
  }
}

// Live controls and their brief, non-interactive flight share glyph state.
private struct GalleryHeartGlyph: View {
  let bookmarked: Bool
  let change: PendingChange?
  let contrast: ColorSchemeContrast
  var body: some View {
    // Only the glyph is painted. The rest of the 44 pt target stays transparent.
    Image(systemName: bookmarked ? "heart.fill" : "heart")
      .font(.system(size: contrast == .increased ? 16 : 14,
                    weight: contrast == .increased ? .bold : .medium))
      .symbolRenderingMode(.monochrome)
      .foregroundStyle(bookmarked ? Color(red: 1, green: 0.36, blue: 0.51) : Color.white)
      .shadow(color: .black.opacity(contrast == .increased ? 1 : 0.76), radius: 0.8)
      .shadow(color: .black.opacity(0.35), radius: 1.8, y: 0.5)
      .frame(width: 18, height: 18)
      .overlay(alignment: .topTrailing) {
        if let change {
          Image(systemName: change.failure == nil ? "clock.fill" : "exclamationmark.circle.fill")
            .font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.white)
            .background(.black.opacity(0.65), in: Circle())
            .offset(x: 5, y: -5)
            .accessibilityHidden(true)
        }
      }
      .padding([.trailing, .bottom], 8)
      .frame(width: 44, height: 44, alignment: .bottomTrailing)
      .contentShape(Rectangle())
  }
}

private struct GalleryCoverDecoration: ViewModifier {
  let artwork: Artwork
  let isNew: Bool
  let showsCaption: Bool
  func body(content: Content) -> some View {
    content
      .clipShape(RoundedRectangle(cornerRadius: 12))
      .overlay(alignment: .topLeading) {
        if showsCaption && isNew {
          Text("NEW").font(.system(size: 9, weight: .semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 4).padding(.vertical, 2)
            .background(.black.opacity(0.5), in: RoundedRectangle(cornerRadius: 4))
            .padding(6).allowsHitTesting(false)
        }
      }
      .overlay(alignment: .topTrailing) {
        if showsCaption && (artwork.pageCount > 1 || artwork.kind == .animation) {
          Label(
            artwork.kind == .animation ? "动图" : String(artwork.pageCount),
            systemImage: artwork.kind == .animation ? "play.fill" : "square.on.square")
            .font(.caption2.bold()).foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(.black.opacity(0.72), in: Capsule()).padding(6)
        }
      }
  }
}

/// The ledger owns *eligibility*. This separate per-cell gate stays closed
/// after the cue is consumed, throughout its delay and flight. Until landing,
/// the normal card contributes geometry, but no background, text, hit area or
/// accessibility action. The gate never owns a decoded bitmap.
@MainActor @Observable
final class GalleryCardSurface {
  let artwork: Artwork
  let showsCaption: Bool
  private let glyph: GalleryHeartGlyph
  private let scheme: ColorScheme
  private(set) var waiting = true
  private(set) var captionVisible = false

  init(artwork: Artwork, showsCaption: Bool, session: SessionStore,
       contrast: ColorSchemeContrast, scheme: ColorScheme) {
    self.artwork = artwork
    self.showsCaption = showsCaption
    self.scheme = scheme
    let change = session.pendingChange(.artworkBookmark, targetID: artwork.id)
    let checked = session.user != nil
      && (change?.enabled ?? session.committedHeart(for: artwork.id) ?? artwork.isBookmarked)
    glyph = GalleryHeartGlyph(bookmarked: checked, change: change, contrast: contrast)
  }

  // Never start a second SwiftUI renderer from inside a view update. The
  // decoded artwork is the moving layer's own contents. Only a few tiny
  // pieces of chrome are needed; they inherit that same transform and clip.
  func decorate(_ face: CALayer, scale: CGFloat) {
    face.masksToBounds = true
    face.cornerRadius = 12
    face.cornerCurve = .continuous
    face.backgroundColor = UIColor(ShaftTheme.placeholder).resolvedColor(
      with: UITraitCollection(userInterfaceStyle: scheme == .dark ? .dark : .light)).cgColor
    guard showsCaption else { return }
    let w = face.bounds.width
    let h = face.bounds.height
    func badge(_ title: String, symbol: String? = nil, right: Bool = false) {
      let font = UIFont.systemFont(ofSize: right ? 11 : 9, weight: right ? .bold : .semibold)
      let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
      let text = title as NSString
      let textSize = text.size(withAttributes: attributes)
      let pad: CGFloat = right ? 6 : 4
      let icon = symbol.flatMap {
        UIImage(systemName: $0, withConfiguration: UIImage.SymbolConfiguration(font: font))?
          .withTintColor(.white, renderingMode: .alwaysOriginal)
      }
      let gap: CGFloat = icon.map { $0.size.width + 4 } ?? 0
      let size = CGSize(width: ceil(textSize.width + pad * 2 + gap), height: ceil(textSize.height + pad))
      let format = UIGraphicsImageRendererFormat()
      format.opaque = false
      format.scale = scale
      let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
        UIColor.black.withAlphaComponent(right ? 0.72 : 0.5).setFill()
        UIBezierPath(roundedRect: CGRect(origin: .zero, size: size),
                     cornerRadius: right ? size.height / 2 : 4).fill()
        if let icon { icon.draw(at: CGPoint(x: pad, y: (size.height - icon.size.height) / 2)) }
        text.draw(at: CGPoint(x: pad + gap, y: (size.height - textSize.height) / 2), withAttributes: attributes)
      }
      let tag = CALayer()
      tag.contents = image.cgImage
      tag.frame = CGRect(origin: CGPoint(x: right ? w - size.width - 6 : 6, y: 6), size: size)
      face.addSublayer(tag)
    }
    badge("NEW")
    if artwork.kind == .animation { badge("动图", symbol: "play.fill", right: true) }
    else if artwork.pageCount > 1 { badge(String(artwork.pageCount), symbol: "square.on.square", right: true) }

    let bold = glyph.contrast == .increased
    let config = UIImage.SymbolConfiguration(pointSize: bold ? 16 : 14, weight: bold ? .bold : .medium)
    let tint: UIColor = glyph.bookmarked ? UIColor(red: 1, green: 0.36, blue: 0.51, alpha: 1) : .white
    if let icon = UIImage(systemName: glyph.bookmarked ? "heart.fill" : "heart", withConfiguration: config) {
      // Draw the small symbol into a transparent tile. SF Symbols can be
      // vector-backed and have no cgImage until drawn.
      let format = UIGraphicsImageRendererFormat()
      format.scale = scale
      format.opaque = false
      let tile = CGSize(width: 32, height: 32)
      let image = UIGraphicsImageRenderer(size: tile, format: format).image { context in
        context.cgContext.setShadow(offset: CGSize(width: 0, height: 0.5), blur: 1.2,
                                    color: UIColor.black.withAlphaComponent(0.8).cgColor)
        let rect = CGRect(x: 16 - icon.size.width / 2, y: 16 - icon.size.height / 2,
                          width: icon.size.width, height: icon.size.height)
        icon.withTintColor(tint, renderingMode: .alwaysOriginal).draw(in: rect)
      }
      let heart = CALayer()
      heart.contents = image.cgImage
      heart.frame = CGRect(x: w - 33, y: h - 33, width: 32, height: 32)
      face.addSublayer(heart)
    }
  }

  func settle(animateCaption: Bool = false) {
    guard waiting else { return }
    waiting = false
    #if DEBUG && targetEnvironment(simulator)
    if GalleryMotionFixture.bookmark {
      GalleryMotionFixture.note("landed", id: artwork.id, x: animateCaption ? 1 : 0)
    }
    #endif
    guard animateCaption && showsCaption else {
      captionVisible = true
      return
    }
    DispatchQueue.main.async { [weak self] in
      withAnimation(.easeOut(duration: 0.14)) { self?.captionVisible = true }
    }
  }

  // UIKit can resolve a warm image during SwiftUI's layout pass.
  func settleAfterLayout() {
    guard waiting else { return }
    DispatchQueue.main.async { [weak self] in self?.settle() }
  }
}

private struct GalleryHitLayerKey: EnvironmentKey {
  static let defaultValue = false
}

private struct GalleryCardSurfaceKey: EnvironmentKey {
  static let defaultValue: GalleryCardSurface? = nil
}

extension EnvironmentValues {
  fileprivate var galleryHitLayer: Bool {
    get { self[GalleryHitLayerKey.self] }
    set { self[GalleryHitLayerKey.self] = newValue }
  }

  var galleryCardSurface: GalleryCardSurface? {
    get { self[GalleryCardSurfaceKey.self] }
    set { self[GalleryCardSurfaceKey.self] = newValue }
  }
}

private struct GalleryCardGate: ViewModifier {
  @Environment(\.galleryMakingRoom) private var makingRoom
  @State private var surface: GalleryCardSurface?
  @State private var transfer: GalleryRefreshHandoff.Tile?
  let picture: ArtworkCard

  init(_ initial: GalleryCardSurface?, picture: ArtworkCard, transfer: GalleryRefreshHandoff.Tile?) {
    _transfer = State(initialValue: transfer)
    _surface = State(initialValue: initial)
    self.picture = picture
  }

  @ViewBuilder
  func body(content: Content) -> some View {
    if let transfer {
      // The outgoing cover and its caption must never open, share or
      // bookmark a different work while the visible identities overlap.
      picture
        .environment(\.galleryRefreshTile, transfer)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityHidden(true)
        .overlay {
          if transfer.landed { content.environment(\.galleryHitLayer, true) }
        }
    } else if let surface {
      // Menu(primaryAction:) has a UIKit accessibility bridge which may
      // survive an outer accessibilityHidden(true). Do not create a menu,
      // navigation link or heart at all until the visible cover has landed.
      // The decoder stays mounted, with the same identity, on both sides.
      picture
        .environment(\.galleryCardSurface, surface)
        .opacity(surface.waiting || makingRoom ? 0 : 1)
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityHidden(true)
        .overlay {
          if !surface.waiting && !makingRoom {
            content.environment(\.galleryHitLayer, true)
          }
        }
    } else {
      content
    }
  }
}

private struct GalleryQuickBookmark: View {
  @Environment(\.galleryBookmarkConfirmation) private var afterConfirmation
  @Environment(\.colorSchemeContrast) private var contrast
  @Environment(SessionStore.self) private var session
  @State private var busy = false
  @State private var error: String?
  let artwork: Artwork
  let signIn: () -> Void

  var body: some View {
    let change = session.pendingChange(.artworkBookmark, targetID: artwork.id)
    let bookmarked = session.user != nil && (change?.enabled ?? session.committedHeart(for: artwork.id) ?? artwork.isBookmarked)
    Button {
      if session.user == nil { signIn() }
      else { toggleBookmark(to: !bookmarked) }
    } label: {
      GalleryHeartGlyph(bookmarked: bookmarked, change: change, contrast: contrast)
    }
    .buttonStyle(.plain)
    .disabled(busy)
    .accessibilityLabel(session.user == nil ? "登录后收藏" : bookmarked ? "取消 Pixiv 收藏" : "收藏到 Pixiv")
    .accessibilityValue(change?.failure != nil ? "同步失败" : change != nil ? "待同步" : "")
    .accessibilityAddTraits(bookmarked ? .isSelected : [])
    .accessibilityIdentifier("artwork.quickBookmark.\(artwork.id)")
    .onChange(of: session.revision) { _, _ in busy = false; error = nil }
    .alert("收藏未保存", isPresented: Binding(
      get: { error != nil }, set: { if !$0 { error = nil } }
    )) {
      Button("好", role: .cancel) {}
    } message: { Text(error ?? "") }
  }

  private func toggleBookmark(to enabled: Bool) {
    #if DEBUG && targetEnvironment(simulator)
    if GalleryMotionFixture.bookmark {
      GalleryMotionFixture.note(enabled ? "heart" : "unheart", id: artwork.id)
    }
    #endif
    let revision = session.revision
    busy = true
    Task { @MainActor in
      defer { if session.revision == revision { busy = false } }
      do {
        try await session.setBookmark(enabled, artworkID: artwork.id, onConfirmed: afterConfirmation)
      } catch {
        if session.revision == revision { self.error = error.localizedDescription }
      }
    }
  }
}

private struct GalleryRelatedWorks: View {
  @Environment(\.dismiss) private var dismiss
  @Environment(SessionStore.self) private var session
  let artwork: Artwork
  @State private var selectedTag: String?

  private var tags: [String] {
    var seen = Set<String>()
    return Array(artwork.tags.filter { !$0.isEmpty && seen.insert($0).inserted }.prefix(8))
  }
  private var activeTag: String? { selectedTag ?? (session.user == nil ? tags.first : nil) }
  private var feed: ArtworkFeed? {
    if let activeTag {
      var options = SearchOptions()
      options.match = .exactTag
      return .search(activeTag, options: options)
    }
    return session.user == nil ? nil : .related(artwork.id)
  }

  var body: some View {
    Group {
      if let feed {
        ArtworkFeedView(feed: feed, emptyMessage: "暂时没有相似作品。") { tagStrip }
      } else {
        ContentUnavailableView("没有可用的关联标签", systemImage: "sparkles.rectangle.stack")
      }
    }
    .navigationTitle("找相似")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
    }
  }

  private var tagStrip: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 8) {
        if session.user != nil {
          tagButton("相关作品", selected: activeTag == nil) { selectedTag = nil }
        }
        ForEach(tags, id: \.self) { tag in
          tagButton(tag, selected: activeTag == tag) { selectedTag = tag }
        }
      }
    }
    .scrollIndicators(.hidden)
  }

  private func tagButton(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) { Text(title).lineLimit(1).frame(minHeight: 44) }
      .buttonStyle(.bordered)
      .tint(selected ? Color.accentColor : .gray)
      .accessibilityAddTraits(selected ? .isSelected : [])
  }
}

/// One fixed-layout projection for the *whole* outgoing face. The outer
/// edge drifts a few points and its center moves about 14% of a column.
/// The card never becomes a hit target and the scroll content does not resize.
private struct GalleryRetreat: GeometryEffect {
  let incomingID: Int64
  var animatableData: CGFloat

  func effectValue(size: CGSize) -> ProjectionTransform {
    let amount = min(1, abs(animatableData))
    let scale = 1 - 0.23 * amount
    let outward: CGFloat = animatableData < 0 ? -1 : 1
    let shift = size.width * 0.135 * amount * outward
    let tx = size.width * (1 - scale) / 2 + shift
    let ty = size.height * (1 - scale) * 0.46
    #if DEBUG && targetEnvironment(simulator)
    // Measure the actual per-frame projection, not the model's end value.
    if amount > 0, size.width > 24, GalleryMotionFixture.enabled {
      GalleryMotionFixture.note("outgoingScale", id: incomingID, x: Double(scale * outward))
    }
    #endif
    return ProjectionTransform(CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: tx, ty: ty))
  }
}

/// No Button here: only the already-visible mark travels with the old work.
private struct RetiringHeart: View {
  @Environment(SessionStore.self) private var session
  @Environment(\.colorSchemeContrast) private var contrast
  let artwork: Artwork

  var body: some View {
    let change = session.pendingChange(.artworkBookmark, targetID: artwork.id)
    let saved = session.user != nil
      && (change?.enabled ?? session.committedHeart(for: artwork.id) ?? artwork.isBookmarked)
    GalleryHeartGlyph(bookmarked: saved, change: change, contrast: contrast)
  }
}

private struct ArtworkCard: View {
  @Environment(\.galleryRefreshTile) private var transfer
  @Environment(\.galleryHitLayer) private var hitLayer
  @Environment(\.galleryCardSurface) private var surface
  @Environment(\.relatedArtworkIDs) private var relatedIDs
  @Environment(\.dynamicTypeSize) private var typeSize
  let artwork: Artwork
  let ratio: Double
  let square: Bool
  let downloaded: Bool
  let showsCaption: Bool

  var body: some View {
    Group {
      if hitLayer {
        Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity)
      } else {
        picture
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
    .accessibilityLabel(artwork.title)
    .accessibilityValue(artwork.pageCount > 1 ? "\(artwork.pageCount) 页" : "")
  }

  private func caption(_ item: Artwork) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(item.title).font(.subheadline.weight(.semibold))
        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
      if !item.creator.isEmpty {
        Text(item.creator).font(.caption).foregroundStyle(ShaftTheme.muted).lineLimit(1)
      }
    }
    .padding(.horizontal, 2)
    .padding(.bottom, 6)
  }

  private var picture: some View {
    let oldRatio: Double? = square ? 1 : transfer?.oldWork?.galleryRatio
    let showingOld = transfer?.switchedLabel == false
    return VStack(alignment: .leading, spacing: 6) {
      Color.clear
        .aspectRatio(showingOld ? (oldRatio ?? ratio) : ratio, contentMode: .fit)
        .overlay {
          PixivImage(
            url: square ? artwork.thumbnail : artwork.uncroppedThumbnail ?? artwork.thumbnail,
            maxPixels: square ? 480 : 760, label: artwork.title, contentMode: .fill,
            cacheThumbnail: true, downloadedCoverID: downloaded ? artwork.id : nil,
            galleryArtworkID: artwork.id)
        }
        .modifier(GalleryCoverDecoration(
          artwork: artwork, isNew: relatedIDs.contains(artwork.id),
          showsCaption: showsCaption && transfer?.switchedLabel != false))
        .accessibilityHidden(true)
      if showsCaption {
        caption(artwork)
          .opacity(surface?.captionVisible == false || transfer?.switchedLabel == false ? 0 : 1)
          .frame(maxWidth: .infinity, alignment: .leading)
          .overlay(alignment: .topLeading) {
            if let transfer, !transfer.holdsOutgoingCard, let old = transfer.oldWork {
              caption(old).opacity(transfer.switchedLabel ? 0 : 1)
            }
          }
      }
    }
    .background(alignment: .topLeading) {
      if let transfer, transfer.holdsOutgoingCard,
         let predecessor = transfer.oldWork, let previous = transfer.previous {
        outgoing(predecessor, image: previous, transfer: transfer)
      }
    }
  }

  private func outgoing(_ old: Artwork, image: UIImage, transfer: GalleryRefreshHandoff.Tile) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Color.clear
        .aspectRatio(square ? 1 : old.galleryRatio, contentMode: .fit)
        .overlay { Image(uiImage: image).resizable().scaledToFill() }
        .modifier(GalleryCoverDecoration(
          artwork: old, isNew: transfer.oldWasNew, showsCaption: showsCaption))
        .overlay(alignment: .bottomTrailing) {
          if showsCaption { RetiringHeart(artwork: old) }
        }
      if showsCaption {
        caption(old).frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .fixedSize(horizontal: false, vertical: true)
    .modifier(GalleryRetreat(incomingID: artwork.id, animatableData: transfer.retreat))
    .opacity(transfer.switchedLabel ? 0 : 1)
    .allowsHitTesting(false)
    .accessibilityHidden(true)
  }
}
