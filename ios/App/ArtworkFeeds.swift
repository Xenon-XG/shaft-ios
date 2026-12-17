import Observation
import PixShaftCore
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

// Observe only the currently selected, visible Home tab. UIKit remains in
// charge of the glass bar, selection, minimization and tab accessibility.
private struct HomeTabActiveKey: EnvironmentKey {
  static let defaultValue = false
}

extension EnvironmentValues {
  var homeTabActive: Bool {
    get { self[HomeTabActiveKey.self] }
    set { self[HomeTabActiveKey.self] = newValue }
  }
}

private func homeGestureNote(_ event: String, _ y: CGFloat = 0) {
  #if DEBUG && targetEnvironment(simulator)
  if GalleryMotionFixture.lifecycleScenario == "tab" || GalleryMotionFixture.lifecycleScenario == "quiettab" {
    GalleryMotionFixture.note(event, id: 0, x: Double(y))
  }
  #endif
}

@MainActor @Observable
final class HomeTabInteraction: NSObject {
  enum Feedback: String {
    case refreshing = "正在刷新", updated = "刷新完成", failed = "刷新失败", held = "下拉换图"
  }

  private(set) var feedback: Feedback?
  private(set) var started = Date()
  private(set) var finished: Date?
  @ObservationIgnored let covers = GalleryRefreshHandoff()
  @ObservationIgnored private var request: UUID?
  @ObservationIgnored private weak var scroll: UIScrollView?
  @ObservationIgnored private var display: CADisplayLink?
  @ObservationIgnored private var startTime = 0.0
  @ObservationIgnored private var distance: CGFloat = 0
  @ObservationIgnored private var duration = 0.0
  @ObservationIgnored private var sampled = false

  func doubleTap(in view: UIScrollView, reduced: Bool, refresh: () -> Void) {
    let remaining = view.contentOffset.y + view.adjustedContentInset.top
    guard feedback != .refreshing else {
      homeGestureNote("busyPair", remaining)
      return
    }
    // A second pair means refresh even while the first return is travelling.
    // It doesn't start a second scroll or wait for the first one to settle.
    if display != nil || remaining <= 1 {
      homeGestureNote(display == nil ? "topPair" : "movingPair", remaining)
      refresh()
      return
    }
    request = nil
    feedback = nil
    homeGestureNote("returnPair", remaining)
    scroll = view
    distance = remaining
    startTime = CACurrentMediaTime()
    duration = min(1.12, 0.5 + Double(remaining / max(1, view.bounds.height)) * 0.30)
    sampled = false
    if reduced {
      place(view, remaining: 0)
      stop(completed: true)
      return
    }
    let clock = CADisplayLink(target: self, selector: #selector(step(_:)))
    display = clock
    clock.add(to: .main, forMode: .common)
  }

  private func place(_ view: UIScrollView, remaining: CGFloat) {
    view.setContentOffset(CGPoint(x: view.contentOffset.x,
                                  y: remaining - view.adjustedContentInset.top), animated: false)
  }

  @objc private func step(_ clock: CADisplayLink) {
    guard let view = scroll, view.window != nil, !view.isTracking, !view.isDragging else {
      stop()
      return
    }
    let t = min(1, max(0, (clock.timestamp - startTime) / duration))
    let left = distance * CGFloat((1 - t) * (1 - t) * (1 + 2 * t))
    place(view, remaining: left)
    if !sampled && t >= 0.35 {
      sampled = true
      homeGestureNote("returnTravel", view.contentOffset.y + view.adjustedContentInset.top)
    }
    if t >= 1 { stop(completed: true) }
  }

  func stop(completed: Bool = false) {
    if let view = scroll {
      homeGestureNote(completed ? "returnDone" : "returnInterrupted",
                      view.contentOffset.y + view.adjustedContentInset.top)
    }
    display?.invalidate()
    display = nil
    scroll = nil
  }

  func reset() {
    stop()
    request = nil
    feedback = nil
    covers.discard()
  }

  func begin(automatic: Bool = false) -> UUID {
    let token = UUID()
    request = token
    started = Date()
    finished = nil
    feedback = .refreshing
    if !automatic { homeGestureNote("showRefresh") }
    #if DEBUG && targetEnvironment(simulator)
    if automatic { GalleryMotionFixture.note("autoNotice", id: 0) }
    #endif
    return token
  }

  // Start the HTTP read immediately. Only applying a fast answer is deferred
  // while old cards are on their way past the viewport.
  func beforeApplyingResponse() async throws {
    while display != nil { try await Task.sleep(for: .milliseconds(16)) }
  }

  func finish(_ token: UUID, success: Bool, automatic: Bool = false, held: Bool = false) {
    guard token == request else { return }
    finished = Date()
    feedback = held ? .held : (success ? .updated : .failed)
    if !automatic { homeGestureNote(success ? "showUpdated" : "showFailure") }
    #if DEBUG && targetEnvironment(simulator)
    if automatic { GalleryMotionFixture.note(held ? "autoHeld" : success ? "autoDone" : "autoFailed", id: 0) }
    #endif
    Task { @MainActor [weak self] in
      try? await Task.sleep(for: .milliseconds(1050))
      guard let self, self.request == token else { return }
      self.feedback = nil
      self.request = nil
    }
  }
}

// A monochrome reading of the AppIcon snail. Center its silhouette, not
// the transparent square from the app icon or the old leading label.
// Its foot reaches forward, the shell catches up and the two feelers lift
// in succession. A completed refresh lets the current stride settle back
// into the original still icon instead of continuing to spin.
private struct PixShaftRefreshMark: View {
  let started: Date
  let finished: Date?
  let reduced: Bool

  var body: some View {
    Group {
      if reduced {
        face(0)
      } else {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { clock in
          let turns = max(0, clock.date.timeIntervalSince(started) / 1.02)
          let limit = finished.map { max(1, ceil($0.timeIntervalSince(started) / 1.02)) }
          face(CGFloat(min(turns, limit ?? turns).truncatingRemainder(dividingBy: 1)))
        }
      }
    }
    .frame(width: 28, height: 26)
    .accessibilityHidden(true)
  }

  private func face(_ phase: CGFloat) -> some View {
    Canvas { context, size in
      let unit = min(size.width, size.height) / 875
      context.translateBy(x: size.width * 0.5, y: size.height * 0.5)
      context.scaleBy(x: unit, y: unit)

      func lift(_ peak: CGFloat, _ span: CGFloat) -> CGFloat {
        let x = max(0, 1 - abs(phase - peak) / span)
        return x * x * (3 - 2 * x)
      }
      let lean = lift(0.30, 0.29) * 86 - lift(0.76, 0.23) * 30
      let push = lift(0.63, 0.33)
      let head = CGPoint(x: 725 + lean, y: 435 - 50 * lift(0.38, 0.36))
      let shell = CGPoint(x: 396 + 76 * push - 42 * lift(0.25, 0.25),
                          y: 578 - 60 * lift(0.50, 0.39))

      func eye(_ index: Int) -> CGFloat {
        287 - 148 * lift(index == 0 ? 0.27 : 0.43, 0.22) + 29 * lift(0.72, 0.15)
      }
      let left = min(shell.x - 235, 167 + 74 * push)
      let right = head.x + 128
      let high = min(eye(0), eye(1)) - 54
      let low = max(816, shell.y + 235)
      context.translateBy(x: -(left + right) / 2, y: -(high + low) / 2)

      var stem = Path()
      stem.move(to: CGPoint(x: 223 + 74 * push, y: 760))
      stem.addLine(to: CGPoint(x: 725 + 28 * push, y: 760))
      stem.addLine(to: head)
      context.stroke(stem, with: .foreground,
                     style: StrokeStyle(lineWidth: 112, lineCap: .round, lineJoin: .round))
      // Opening and closing the shell makes rotation visible on a 28 pt tile.
      let gap = 52 * lift(0.5, 0.45)
      let turn = Double(phase * 360 - 200)
      var ring = Path()
      ring.addArc(center: shell, radius: 179, startAngle: .degrees(turn + Double(gap)),
                  endAngle: .degrees(turn + 359.99 - Double(gap)), clockwise: false)
      context.stroke(ring, with: .foreground,
                     style: StrokeStyle(lineWidth: 112, lineCap: .round))
      for index in 0...1 {
        let x = head.x + (index == 0 ? -69 : 74)
        let y = eye(index)
        let dot = Path(ellipseIn: CGRect(x: x - 54, y: y - 54, width: 108, height: 108))
        context.fill(dot, with: .foreground)
      }
    }
  }
}

private struct HomeRefreshNotice: View {
  let interaction: HomeTabInteraction
  @Environment(\.accessibilityReduceMotion) private var systemReduced
  private var reduced: Bool {
    #if DEBUG && targetEnvironment(simulator)
    systemReduced || GalleryMotionFixture.reduceMotion
    #else
    systemReduced
    #endif
  }

  var body: some View {
    ZStack {
      if let status = interaction.feedback {
        VStack(spacing: 0) {
          PixShaftRefreshMark(
            started: interaction.started, finished: interaction.finished, reduced: reduced)
          Text(status.rawValue)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.primary)
            .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.vertical, 2)
        .padding(.horizontal, 7)
        .foregroundStyle(.primary)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
          RoundedRectangle(cornerRadius: 14, style: .continuous)
            .stroke(.primary.opacity(0.08), lineWidth: 0.5)
        }
        .shadow(color: .black.opacity(0.07), radius: 4, y: 1)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status.rawValue)
        .accessibilityIdentifier(status == .refreshing ? "home.refresh.active" : "home.refresh.result")
        .transition(.opacity)
        .onAppear { homeGestureNote("noticeVisible") }
      }
    }
    .animation(reduced ? nil : .easeOut(duration: 0.14), value: interaction.feedback != nil)
    .allowsHitTesting(false)
  }
}

// The minimized bar expands between taps. Its native recognizers can win
// against a two-tap recognizer before the second tap is even delivered.
// Observe complete single touches, in window coordinates, and pair them at
// the owner instead. Never turn a long press, a drag or a cancel into a tap.
private final class HomeTabPress: UIGestureRecognizer {
  private weak var finger: UITouch?
  private var start = CGPoint.zero
  private var began = 0.0
  var complete: ((CGPoint, TimeInterval) -> Bool)?
  var abandon: (() -> Void)?

  override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    guard finger == nil, touches.count == 1, let touch = touches.first else { cancelTap(); return }
    finger = touch
    start = touch.location(in: view)
    began = touch.timestamp
  }

  private func matches(_ touches: Set<UITouch>) -> Bool {
    guard let finger, touches.count == 1, touches.first === finger else { return false }
    let point = finger.location(in: view)
    return hypot(point.x - start.x, point.y - start.y) <= 14
  }

  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
    if !matches(touches) { cancelTap() }
  }

  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    guard matches(touches), let finger, finger.timestamp - began < 0.42 else { cancelTap(); return }
    // Pass through a first tap (including expansion); own only a complete pair.
    let consumed = complete?(start, began) ?? false
    state = consumed ? .recognized : .failed
  }

  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { cancelTap() }

  private func cancelTap() {
    abandon?()
    state = .failed
  }

  override func reset() {
    super.reset()
    finger = nil
  }
}

private struct HomeTabTouchReader: UIViewRepresentable {
  let interaction: HomeTabInteraction
  let reduced: Bool
  let listenToTab: Bool
  let inspect: @MainActor () -> Void
  let refresh: @MainActor () -> Void

  func makeUIView(context: Context) -> Observer { Observer(frame: .zero) }

  func updateUIView(_ view: Observer, context: Context) {
    view.interaction = interaction
    #if DEBUG && targetEnvironment(simulator)
    view.reduced = reduced || GalleryMotionFixture.reduceMotion
    #else
    view.reduced = reduced
    #endif
    view.inspect = inspect
    view.refresh = listenToTab ? refresh : nil
    if !listenToTab { view.stopListening() }
  }

  static func dismantleUIView(_ view: Observer, coordinator: ()) {
    view.detach()
    view.refresh = nil
    view.inspect = nil
    view.interaction?.stop()
  }

  final class Observer: UIView, UIGestureRecognizerDelegate {
    weak var interaction: HomeTabInteraction?
    var reduced = false
    var inspect: (@MainActor () -> Void)?
    var refresh: (@MainActor () -> Void)?
    func stopListening() {
      firstPress = nil
      if interaction != nil { interaction?.stop() }
    }
    private weak var acceptedBar: UITabBar?
    private var firstPress: (point: CGPoint, time: TimeInterval)?
    private lazy var pair: HomeTabPress = {
      let recognizer = HomeTabPress(target: nil, action: nil)
      recognizer.cancelsTouchesInView = true
      recognizer.delaysTouchesBegan = false
      recognizer.delaysTouchesEnded = true
      recognizer.delegate = self
      recognizer.complete = { [weak self] point, time in
        self?.finishPress(point, time: time) ?? false
      }
      recognizer.abandon = { [weak self] in
        self?.firstPress = nil
        homeGestureNote("abandonedTab")
      }
      return recognizer
    }()

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      isAccessibilityElement = false
      accessibilityElementsHidden = true
    }
    required init?(coder: NSCoder) { return nil }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      detach()
      window?.addGestureRecognizer(pair)
    }

    func detach() {
      pair.view?.removeGestureRecognizer(pair)
      acceptedBar = nil
      firstPress = nil
    }

    private func ancestor<T: UIView>(_ type: T.Type, from child: UIView?) -> T? {
      var next = child
      while let view = next {
        if let result = view as? T { return result }
        next = view.superview
      }
      return nil
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
      // Observe the first touch-down, not just a completed tap. Never
      // participate in the content gesture or delay a menu/pan recognizer.
      if let scroller = ancestor(UIScrollView.self, from: superview),
         let target = touch.view, ancestor(UITabBar.self, from: target) == nil,
         target === scroller || target.isDescendant(of: scroller)
           || scroller.bounds.contains(touch.location(in: scroller)) {
        inspect?()
        firstPress = nil
        return false
      }
      guard refresh != nil else { return false }
      // No transparent hit overlay; touches outside the selected native tab
      // never participate. Do not replace the tab controller's delegate.
      guard let window, let bar = ancestor(UITabBar.self, from: touch.view),
            !bar.isHidden, let items = bar.items, let first = items.first,
            bar.selectedItem === first else { firstPress = nil; return false }
      let point = touch.location(in: bar)
      let frame = first.accessibilityFrame
      let bounds = bar.bounds
      let slot = bounds.width / CGFloat(items.count)
      let leading = bar.effectiveUserInterfaceLayoutDirection == .rightToLeft
        ? bounds.maxX - point.x : point.x - bounds.minX
      let exposed = frame.width >= 22 && frame.width < bounds.width * 0.5 && frame.height >= 22
      let hit = exposed
        ? frame.insetBy(dx: -3, dy: -3).contains(window.convert(touch.location(in: window), to: window.screen.coordinateSpace))
        : leading >= 0 && leading <= max(68, slot + 12)
      homeGestureNote(hit ? "homeTouch" : "otherTab", point.x)
      if hit { acceptedBar = bar } else { firstPress = nil }
      return hit
    }

    private func finishPress(_ point: CGPoint, time: TimeInterval) -> Bool {
      let previous = firstPress
      firstPress = nil
      guard let previous, time > previous.time, time - previous.time <= 0.48,
            hypot(point.x - previous.point.x, point.y - previous.point.y) < 40 else {
        firstPress = (point, time)
        homeGestureNote("firstPress", point.x)
        return false
      }
      homeGestureNote("pairedPress", CGFloat(time - previous.time))
      guard window != nil, let bar = acceptedBar, let first = bar.items?.first,
            bar.selectedItem === first, let refresh,
            let view = ancestor(UIScrollView.self, from: superview)
      else { homeGestureNote("detachedTab"); return false }
      interaction?.doubleTap(in: view, reduced: reduced, refresh: refresh)
      return true
    }
  }
}


enum DiscoverSection: String, CaseIterable {
  case recommendations = "推荐"
  case latestArt = "最新插画"
  case latestManga = "最新漫画"

  var feed: ArtworkFeed {
    switch self {
    case .recommendations: .recommendations
    case .latestArt: .latest(.illustration)
    case .latestManga: .latest(.manga)
    }
  }
}

struct DiscoverView: View {
  @Environment(SessionStore.self) private var session
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.homeTabActive) private var homeSelected
  private var tabInteraction: HomeTabInteraction { feedModel.homeInteraction }
  let openRankings: () -> Void
  @State private var destination: DiscoveryDestination?
  @Binding var pureBrowsing: Bool
  @Binding var section: DiscoverSection
  let feedModel: FeedModel<ArtworkFeed, Artwork>

  private enum DiscoveryDestination: Hashable {
    case trending, following, shaft
  }

  var body: some View {
    Group {
      if session.user != nil || section == .recommendations {
        // The controls are the first normal row, not a toolbar or an overlay.
        // Only that row receives the initial status inset: the artwork can
        // reach the display edge as the user scrolls it out of view.
        GeometryReader { geometry in
          ArtworkFeedView(
            feed: section.feed, emptyMessage: "暂时没有作品。", immersive: pureBrowsing, retainedModel: feedModel
          ) {
            if !pureBrowsing {
              discoveryControls(safeTop: geometry.safeAreaInsets.top)
                .padding(.top, geometry.safeAreaInsets.top)
            }
          }
            .modifier(DiscoverTopEdge(hidden: !pureBrowsing))
            .environment(tabInteraction)
            .environment(\.homeTabActive, homeSelected && destination == nil)
            .environment(\.homeRecommendations, section == .recommendations && destination == nil)
            .overlay(alignment: .top) {
              if !pureBrowsing {
                HomeRefreshNotice(interaction: tabInteraction)
                  .frame(maxWidth: .infinity, alignment: .center)
                  .padding(.top, geometry.safeAreaInsets.top + (typeSize.isAccessibilitySize ? 106
                    : geometry.size.width < 372 || typeSize > .large ? 60 : 12))
                  .allowsHitTesting(false)
              } else {
                LinearGradient(colors: [ShaftTheme.background.opacity(0.82), .clear],
                               startPoint: .top, endPoint: .bottom)
                  .frame(height: geometry.safeAreaInsets.top + 10)
                  .transition(.opacity)
                  .allowsHitTesting(false)
                  .accessibilityHidden(true)
              }
            }
            .overlay(alignment: .bottomLeading) {
              ZStack {
                if pureBrowsing {
                  Button { leaveLegacyPureBrowsing() } label: {
                    Label("退出纯看图", systemImage: "rectangle.compress.vertical")
                      .labelStyle(.iconOnly)
                      .frame(width: 44, height: 44)
                      .contentShape(Circle())
                  }
                  .buttonStyle(.plain)
                  .modifier(DiscoverExitSurface())
                  .accessibilityIdentifier("discover.exitPureBrowsing")
                  .padding(14)
                  .transition(.opacity.combined(with: .scale(scale: 0.94)))
                }
              }
            }
            .ignoresSafeArea(.container, edges: .top)
        }
      } else {
        ScrollView {
          VStack(alignment: .leading, spacing: 16) {
            // A guest who changes category still needs a route back to 推荐.
            discoveryControls(safeTop: 0)
            ShaftStatus(title: "登录后浏览最新投稿", icon: "person.crop.circle")
            PixivSignInAction().frame(maxWidth: .infinity)
          }
          .padding(.horizontal, 20).padding(.vertical, 12).frame(maxWidth: 720)
          .frame(maxWidth: .infinity)
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(ShaftTheme.background)
    .navigationTitle(section.rawValue)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar(.hidden, for: .navigationBar)
    .navigationDestination(item: $destination) { target in
      switch target {
      case .trending: DiscoveryViews()
      case .following: FollowingWorksView()
      case .shaft: ShaftDiscoveryView().navigationTitle("Shaft 发现")
      }
    }
    .onChange(of: session.user?.id) { _, userID in
      if userID == nil { section = .recommendations }
    }
  }

  private func discoveryControls(safeTop: CGFloat) -> some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
      : AnyLayout(HStackLayout(spacing: 4))
    return layout {
      Menu {
        ForEach(DiscoverSection.allCases, id: \.self) { source in
          Button {
            section = source
          } label: {
            if source == section {
              Label(source.rawValue, systemImage: "checkmark")
            } else {
              Text(source.rawValue)
            }
          }
        }
      } label: {
        HStack(spacing: 6) {
          Text(section.rawValue).font(.headline).foregroundStyle(.primary)
          Image(systemName: "chevron.down")
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            .accessibilityHidden(true)
        }
        .frame(minWidth: 44, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
      }
      .menuIndicator(.hidden)
      .accessibilityLabel(section.rawValue)
      .accessibilityHint("切换推荐、最新插画或最新漫画")
      .accessibilityIdentifier("discover.section")
      .modifier(DiscoverControlFade(safeTop: safeTop))
      if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
      HStack(spacing: 0) {
        exploreMenu
        if session.user != nil || section == .recommendations {
          GalleryOptionsButton()
        }
      }
      .font(.body)
      .modifier(DiscoverControlFade(safeTop: safeTop))
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  // An upgrade may still have the previous immersive preference saved.
  // Keep its one-way exit, but there is no longer a control to enter it.
  private func leaveLegacyPureBrowsing() {
    #if DEBUG && targetEnvironment(simulator)
    if GalleryMotionFixture.bookmark {
      GalleryMotionFixture.note("return", id: 0)
    }
    #endif
    withAnimation(reduceMotion ? nil : .smooth(duration: 0.28)) {
      pureBrowsing = false
    }
  }

  private var exploreMenu: some View {
    Menu {
      Button(action: openRankings) {
        Label("作品排行榜", systemImage: "chart.bar.xaxis")
      }
      .accessibilityIdentifier("discover.rankings")
      Button { destination = .trending } label: {
        Label("热门与特辑", systemImage: "flame")
      }
      .accessibilityIdentifier("discover.trending")
      Button { destination = .following } label: {
        Label("关注动态", systemImage: "person.2")
      }
      .accessibilityIdentifier("discover.following")
      Divider()
      Button { destination = .shaft } label: {
        Label("Shaft 发现", systemImage: "safari")
      }
      .accessibilityIdentifier("discover.shaft")
    } label: {
      Label("探索", systemImage: "safari")
        .labelStyle(.iconOnly)
        .frame(minWidth: 44, minHeight: 44)
        .contentShape(Rectangle())
    }
    .menuIndicator(.hidden)
    .accessibilityIdentifier("discover.explore")
    .accessibilityHint("作品排行榜、热门与特辑、关注动态和 Shaft 发现")
  }
}

// A partial scroll can stop with the controls right behind the system clock.
// Fade just the controls, never the pictures or the scroll view. Observe each
// group separately so the second line at accessibility sizes stays usable.
private struct DiscoverControlFade: ViewModifier {
  let safeTop: CGFloat
  @State private var reservedSize: CGSize?

  func body(content: Content) -> some View {
    if safeTop > 0 {
      let inset = safeTop
      // A system Menu can keep an accessible, tappable backing control
      // after its visual effect reaches zero. Remove the control itself;
      // keep the same geometry so the feed never moves under the finger.
      ZStack(alignment: .leading) {
        if let reservedSize {
          Color.clear
            .frame(width: reservedSize.width, height: reservedSize.height)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        } else {
          content
        }
      }
      .onGeometryChange(for: CGSize?.self) { geometry -> CGSize? in
        guard geometry.size.width > 0, geometry.size.height > 0,
              geometry.frame(in: .scrollView).minY <= inset - 8
        else { return nil }
        return geometry.size
      } action: { reservedSize = $0 }
      .visualEffect { effect, geometry in
        let y = geometry.frame(in: .scrollView).minY
        // Fade the active controls before the status icons, not the artwork.
        return effect.opacity(Double(min(1, max(0, (y - inset + 8) / 20))))
      }
    } else {
      content
    }
  }
}

// The system still owns the bottom glass tab bar and its scroll animation.
// Suppress only the top edge mist on the normal discovery scroll view.
private struct DiscoverTopEdge: ViewModifier {
  let hidden: Bool

  func body(content: Content) -> some View {
    #if compiler(>=6.2)
    if #available(iOS 26.0, *) {
      content.scrollEdgeEffectHidden(hidden, for: .top)
    } else {
      content
    }
    #else
    content
    #endif
  }
}

// Only the standalone exit control floats on the artwork.
private struct DiscoverExitSurface: ViewModifier {
  @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(\.colorSchemeContrast) private var contrast

  func body(content: Content) -> some View {
    if reduceTransparency || contrast == .increased {
      content
        .background(ShaftTheme.surface, in: Circle())
        .overlay { Circle().strokeBorder(Color.primary.opacity(0.5), lineWidth: 1) }
    } else {
      #if compiler(>=6.2)
      if #available(iOS 26.0, *) {
        content.glassEffect(.regular.interactive(!reduceMotion), in: Circle())
      } else {
        content.background(.regularMaterial, in: Circle())
      }
      #else
      content.background(.regularMaterial, in: Circle())
      #endif
    }
  }
}

struct RankingsView: View {
  @State private var mode = Ranking.daily
  @State private var category = ArtworkCategory.illustration
  @State private var day: Date?

  var body: some View {
    VStack(spacing: 0) {
      BrowseSections(title: "排行类别", values: ArtworkCategory.allCases, selection: $category) {
        $0 == .illustration ? "插画" : "漫画"
      }
      .padding(.horizontal, 20).frame(maxWidth: 720)
      RankingControls(mode: $mode, date: $day)
      ArtworkFeedView(
        feed: .ranking(mode, category: category, date: day.map(rankingDay)),
        emptyMessage: "这个榜单暂时没有作品。")
    }
    .background(ShaftTheme.background)
    .navigationTitle("排行榜")
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        GalleryOptionsButton()
        NavigationLink {
          ShaftChartsView()
        } label: {
          Label("Shaft 扩展榜单", systemImage: "chart.bar")
        }
      }
    }
  }
}

struct RankingControls: View {
  @Binding var mode: Ranking
  @Binding var date: Date?
  @State private var choosingDate = false
  @State private var draftDate: Date?

  var body: some View {
    VStack(spacing: 2) {
      ViewThatFits(in: .horizontal) {
        HStack { periods; Spacer(minLength: 8); dateButton }
        VStack(alignment: .leading, spacing: 0) { periods; dateButton }
      }
      if let date {
        HStack {
          stepDay(-1, from: date)
          stepDay(1, from: date)
          Spacer(minLength: 8)
          Button { self.date = nil } label: {
            Label("回到最新", systemImage: "clock.arrow.circlepath")
              .font(.subheadline.weight(.medium)).frame(minHeight: 44).contentShape(Rectangle())
          }
          .accessibilityIdentifier("rankings.latest")
        }
      }
    }
    .padding(.horizontal, 20)
    .frame(maxWidth: 720)
    .sheet(isPresented: $choosingDate) {
      NavigationStack {
        DatePicker(
          "榜单日期",
          selection: Binding(
            get: { draftDate ?? Date() }, set: { draftDate = $0 }
          ), in: ...Date(), displayedComponents: .date
        )
        .datePickerStyle(.graphical)
        .padding(20)
        .navigationTitle("选择榜单日期")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
          ToolbarItem(placement: .cancellationAction) {
            Button("取消", systemImage: "xmark") { choosingDate = false }
              .labelStyle(.iconOnly)
          }
          ToolbarItem(placement: .confirmationAction) {
            Button("完成", systemImage: "checkmark") {
              date = draftDate
              choosingDate = false
            }
            .labelStyle(.iconOnly)
            .accessibilityIdentifier("rankings.dateDone")
          }
        }
      }
      .presentationDetents([.medium, .large])
      .presentationDragIndicator(.visible)
    }
  }

  private var periods: some View {
    Picker("排行周期", selection: $mode) {
      Text("日榜").tag(Ranking.daily)
      Text("周榜").tag(Ranking.weekly)
      Text("月榜").tag(Ranking.monthly)
    }
    .pickerStyle(.segmented)
    .frame(minWidth: 154, maxWidth: 350, minHeight: 44)
  }

  private var dateButton: some View {
    Button {
      draftDate = date
      choosingDate = true
    } label: {
      Label(date?.formatted(.dateTime.month().day()) ?? "最新", systemImage: "calendar")
        .font(.subheadline.weight(.semibold))
        .fixedSize().padding(.horizontal, 12).padding(.vertical, 7)
        .background(.tint.opacity(0.08), in: Capsule())
        .frame(minHeight: 44).contentShape(Rectangle())
    }
    .accessibilityLabel("选择榜单日期")
    .accessibilityValue(date?.formatted(date: .complete, time: .omitted) ?? "最新")
    .accessibilityIdentifier("rankings.date")
  }

  private func stepDay(_ offset: Int, from day: Date) -> some View {
    let calendar = Calendar.current
    let next = calendar.date(byAdding: .day, value: offset, to: calendar.startOfDay(for: day))
    return Button {
      if let next { date = next }
    } label: {
      Label(offset < 0 ? "前一天" : "后一天", systemImage: offset < 0 ? "chevron.left" : "chevron.right")
        .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
    }
    .disabled(next.map { $0 > calendar.startOfDay(for: .now) } ?? true)
    .accessibilityIdentifier(offset < 0 ? "rankings.previousDay" : "rankings.nextDay")
  }
}

func rankingDay(_ date: Date) -> String {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = .current
  let components = calendar.dateComponents([.year, .month, .day], from: date)
  return String(
    format: "%04d-%02d-%02d", components.year ?? 0, components.month ?? 0,
    components.day ?? 0)
}

struct SearchView: View {
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  @Environment(SearchLibrary.self) private var history
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var text = ""
  @State private var keyword = ""
  @FocusState private var draftFocused: Bool
  @State private var focusOnInput = false
  @State private var tagMatches: [TrendingTag] = []
  @State private var matchedInput: SuggestionInput?

  private struct SuggestionInput: Hashable {
    let text: String
    let session: UUID
    let focused: Bool
  }
  @State private var options = SearchOptions()
  @State private var direct: PixivWorkLink?
  @State private var invalidLink = false
  @State private var initialQuery: String?

  init(query: String? = nil, options: SearchOptions = SearchOptions()) {
    _initialQuery = State(initialValue: query)
    _options = State(initialValue: options)
  }

  var body: some View {
    Group {
      if keyword.isEmpty {
        searchLanding
      } else if preferences.showsRestrictedRanking, session.user != nil,
                let rating = options.rating, rating != .safeOnly {
        EligibleArtworkFeed(
          source: .search(keyword, options), emptyMessage: "Pixiv 未返回当前账号可显示且符合筛选的作品。"
        ) { searchResultHeader }
      } else {
        ArtworkFeedView(feed: .search(keyword, options: safeOptions), emptyMessage: "没有匹配的作品。") {
          searchResultHeader
        }
      }
    }
    .background(ShaftTheme.background)
    .navigationTitle(keyword.isEmpty ? "搜索" : "搜索结果")
    .toolbar {
      ToolbarItemGroup(placement: .topBarTrailing) {
        if keyword.isEmpty {
          SearchHistoryButton(scope: .artwork, select: restore)
        } else {
          SearchPinButton(keyword: keyword, scope: .artwork, options: options)
          GalleryOptionsButton()
        }
      }
    }
    .onAppear {
      if let query = initialQuery {
        initialQuery = nil
        text = query
        submit(query)
      }
    }
    .navigationDestination(item: $direct) { link in PixivLinkScreen(link: link) }
    .alert("无法识别链接", isPresented: $invalidLink) {
      Button("好", role: .cancel) {}
    } message: {
      Text("请粘贴一条 Pixiv 作品、画师或小说链接。")
    }
  }

  private var searchResultHeader: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 4) {
          Text("搜索结果").font(.caption).foregroundStyle(.secondary)
          Text(keyword).font(.headline).textSelection(.enabled)
            .accessibilityIdentifier("search.committedQuery")
        }
        Spacer(minLength: 12)
        Button("重新搜索", systemImage: "pencil") {
          text = keyword
          focusOnInput = true
          keyword = ""
        }
        .font(.subheadline)
        .labelStyle(.titleAndIcon)
        .accessibilityIdentifier("search.editQuery")
      }
      SearchFiltersButton(options: $options, keyword: keyword, showsTitle: true, plainTitle: "筛选")
        .buttonStyle(.plain)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 4)
  }

  private var safeOptions: SearchOptions {
    var safe = options
    safe.rating = nil
    return safe
  }

  private var searchLanding: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        entryField
        directSuggestions
        let entries = actualQueries
        if draftFocused {
          rememberedSearches("最近搜索", entries: entries.filter { !$0.pinned }, focused: true)
          keywordSuggestions
        }
        searchDestinations
        SearchQuickFilters(options: $options, keyword: keyword)
        Text("纯数字按作品 ID 打开，也可从建议中选画师或小说。")
          .font(.footnote).foregroundStyle(.secondary)
        rememberedSearches("已固定", entries: entries.filter(\.pinned))
        if !draftFocused {
          rememberedSearches("最近搜索", entries: entries.filter { !$0.pinned })
        }
      }
      .padding(20).frame(maxWidth: 720).frame(maxWidth: .infinity)
    }
    .scrollDismissesKeyboard(.interactively)
    .task {
      guard focusOnInput else { return }
      focusOnInput = false
      draftFocused = true
    }
    .task(id: currentSuggestionInput) {
      let input = currentSuggestionInput
      guard input.focused, session.user != nil, case .query = PixivSearchInput(input.text),
            let prefix = SearchTerms(input.text).completionPrefix else { return }
      do {
        try await Task.sleep(for: .milliseconds(350))
        let found = try await session.request { access in
          guard let access else { return [TrendingTag]() }
          return try await session.client.searchTags(prefix, access: access)
        }
        try Task.checkCancellation()
        guard currentSuggestionInput == input else { return }
        matchedInput = input
        tagMatches = found
      } catch {}
    }
  }

  private var currentSuggestionInput: SuggestionInput {
    .init(text: text, session: session.revision, focused: draftFocused)
  }

  private var entryField: some View {
    HStack(spacing: 10) {
      Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
      TextField("标签、关键词、作品 ID 或 Pixiv 链接", text: $text)
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .submitLabel(.search)
        .focused($draftFocused)
        .accessibilityIdentifier("search.query")
        .onSubmit { submit(text) }
      if !text.isEmpty {
        Button("清除", systemImage: "xmark.circle.fill") { text = "" }
          .labelStyle(.iconOnly)
          .frame(minWidth: 36, minHeight: 44)
          .accessibilityIdentifier("search.clearDraft")
        Button("搜索", systemImage: "arrow.right") { submit(text) }
          .labelStyle(.iconOnly)
          .frame(minWidth: 36, minHeight: 44)
          .accessibilityIdentifier("search.submit")
      }
    }
    .buttonStyle(.plain)
    .padding(.horizontal, 12)
    .frame(minHeight: 48)
    .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 12))
  }

  @ViewBuilder private var directSuggestions: some View {
    switch PixivSearchInput(text) {
    case .id(let id):
      BrowseLinks {
        Button("打开作品 \(id)", systemImage: "photo") { open(.artwork(id)) }
        Button("打开画师 \(id)", systemImage: "paintbrush") { open(.artist(id)) }
        Button("打开小说 \(id)", systemImage: "book") { open(.novel(id)) }
      }
    case .work(let link):
      Button("打开 Pixiv 链接", systemImage: "link") { open(link) }
        .frame(minHeight: 44)
        .accessibilityIdentifier("search.openPixivLink")
    default:
      EmptyView()
    }
  }

  @ViewBuilder private var keywordSuggestions: some View {
    if matchedInput == currentSuggestionInput, text.last?.isWhitespace != true, !tagMatches.isEmpty {
      BrowseSectionTitle(title: "标签建议")
      BrowseLinks {
        ForEach(tagMatches.prefix(6)) { item in
          Button {
            let completed = SearchTerms(text).completing(with: item.name)
            text = completed
            submit(completed)
          } label: {
            BrowseRow(title: item.name, symbol: "number", detail: item.translation)
          }
        }
      }
    }
  }

  private var searchDestinations: some View {
    Group {
      if typeSize.isAccessibilitySize {
        VStack(spacing: 2) { destinationButtons }
      } else {
        HStack(alignment: .top, spacing: 8) { destinationButtons }
      }
    }
    .buttonStyle(.plain)
    .accessibilityElement(children: .contain)
    .accessibilityLabel("搜索类型")
  }

  @ViewBuilder private var destinationButtons: some View {
    Button { draftFocused = true } label: {
      BrowseShortcutLabel(title: "作品", symbol: "photo.on.rectangle", selected: true)
    }
    .accessibilityLabel("搜索作品")
    .accessibilityAddTraits(.isSelected)
    .accessibilityIdentifier("search.artworks")
    NavigationLink { ArtistSearchView(query: destinationQuery) } label: {
      BrowseShortcutLabel(title: "画师", symbol: "paintbrush.fill")
    }
    .accessibilityLabel("搜索画师")
    .accessibilityIdentifier("search.artists")
    NavigationLink { NovelsView(query: destinationQuery) } label: {
      BrowseShortcutLabel(title: "小说", symbol: "book.fill")
    }
    .accessibilityLabel("搜索小说")
    .accessibilityIdentifier("search.novels")
  }

  private var destinationQuery: String? {
    let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return value.isEmpty ? nil : value
  }

  @ViewBuilder private func rememberedSearches(
    _ title: String, entries: [RememberedSearch], focused: Bool = false
  ) -> some View {
    if !entries.isEmpty {
      BrowseSectionTitle(title: title).padding(.top, 8)
      BrowseLinks {
        ForEach(entries.prefix(6)) { entry in
          Button {
            restore(entry.text)
          } label: {
            BrowseRow(title: entry.text, symbol: entry.pinned ? "pin.fill" : "clock",
                      detail: entry.tagTranslation ?? (entry.hasFilters ? "含筛选条件" : nil))
          }
          .accessibilityIdentifier(focused ? "search.focusedRecent.\(entry.text)" : "search.entry.\(entry.id)")
          .contextMenu {
            Button(entry.pinned ? "取消固定" : "固定搜索", systemImage: entry.pinned ? "pin.slash" : "pin") {
              history.togglePin(entry, in: .artwork)
            }
          }
        }
      }
    }
  }

  private var actualQueries: [RememberedSearch] {
    history.entries(in: .artwork).filter { if case .query = PixivSearchInput($0.text) { true } else { false } }
  }

  private func restore(_ query: String) {
    draftFocused = false
    options = history.options(for: query, in: .artwork, signedIn: session.user != nil)
    text = query
    submit(query)
  }

  private func submit(_ query: String) {
    switch PixivSearchInput(query) {
    case .empty: return
    case .id(let id): open(.artwork(id))
    case .work(let link): open(link)
    case .invalidLink:
      draftFocused = false
      invalidLink = true
    case .query(let value):
      draftFocused = false
      text = value
      history.record(value, in: .artwork, options: options)
      keyword = value
    }
  }

  private func open(_ link: PixivWorkLink) {
    draftFocused = false
    direct = link
  }
}

struct ArtworkFeedView<Header: View>: View {
  @Environment(SessionStore.self) private var session
  @Environment(AppPreferences.self) private var preferences
  let feed: ArtworkFeed
  let emptyMessage: String
  var contentRevision: Int = 0
  let header: () -> Header
  var immersive = false
  let retainedModel: FeedModel<ArtworkFeed, Artwork>?

  init(feed: ArtworkFeed, emptyMessage: String, contentRevision: Int = 0, immersive: Bool = false,
       retainedModel: FeedModel<ArtworkFeed, Artwork>? = nil,
       @ViewBuilder header: @escaping () -> Header = { EmptyView() }) {
    self.feed = feed
    self.emptyMessage = emptyMessage
    self.contentRevision = contentRevision
    self.immersive = immersive
    self.retainedModel = retainedModel
    self.header = header
  }

  private var ownBookmarks: Bool {
    if case .bookmarks(let owner, _, _) = feed { return session.user?.id == owner }
    return false
  }

  private var searchFilter: ContentFilter {
    var filter = preferences.filter
    if case .search(_, _, let options) = feed, let visibility = options.aiVisibility {
      filter.aiVisibility = visibility
    }
    return filter
  }

  private var searchPagingLane: SearchCoverWarmup.Lane? {
    if case .search = feed { return .ordinary }
    return nil
  }

  var body: some View {
    #if DEBUG && targetEnvironment(simulator)
    let key = GalleryMotionFixture.enabled ? nil : feed.snapshotKey(accountID: session.user?.id)
    #else
    let key = feed.snapshotKey(accountID: session.user?.id)
    #endif
    let revision = session.revision
    let filter = searchFilter
    let snapshotReader = self.snapshotReader(key: key, filter: filter)
    PagedFeedView(
      feed: feed, emptyMessage: emptyMessage,
      contentRevision: contentRevision &+ preferences.filterRevision,
      fallbackURL: feed.pixivWebURL,
      immersive: immersive, searchPagingLane: searchPagingLane,
      snapshot: snapshotReader,
      retainedModel: retainedModel,
      header: header,
      loadPage: { feed, cursor, access in
        let version = session.bookmarkRevision
        let page = try await session.client.feed(feed, cursor: cursor, access: access)
        if access != nil { session.reconcileHearts(page.items, requestedAt: version, session: revision) }
        if cursor == nil, let key, session.revision == revision, !Task.isCancelled {
          await session.snapshots.save(page.items, for: key)
        }
        return page.filtering { filter.allows($0) }
      }
    ) { items in
      ArtworkGrid(artworks: items, ownBookmarks: ownBookmarks)
    }
  }

  private func snapshotReader(
    key: FeedSnapshotKey?, filter: ContentFilter
  ) -> FeedModel<ArtworkFeed, Artwork>.SnapshotReader? {
    #if DEBUG && targetEnvironment(simulator)
    if retainedModel != nil, let scenario = GalleryMotionFixture.lifecycleScenario,
       ["lock", "autocache", "readcache", "samecache", "scrollcache", "failcache"].contains(scenario) {
      return { await GalleryMotionFixture.lifecycleSnapshot().filter { filter.allows($0) } }
    }
    #endif
    return key.map { key in
      {
        let cached: [Artwork] = await session.snapshots.load(for: key)
        return cached.filter { filter.allows($0) }
      }
    }
  }
}

/// Scroll geometry is quantized to one third of a viewport. This is a
/// runway, not a per-row appear callback: a very fast swipe can load while
/// the current results still fill several hundred points below the screen.
private struct SearchRunway: Equatable, Sendable {
  let band: Int
  let quartersRemaining: Int
  let short: Bool

  static let unknown = Self(band: -1, quartersRemaining: Int.max, short: false)

  static func measure(_ proxy: GeometryProxy) -> Self {
    // bounds(of:) converts the scroll viewport INTO this content's coordinates.
    guard let viewport = proxy.bounds(of: .scrollView), viewport.height >= 40,
          viewport.height.isFinite, viewport.minY.isFinite, proxy.size.height.isFinite
    else { return .unknown }
    let runway = max(0, proxy.size.height - viewport.maxY)
    let band = max(0, viewport.minY / viewport.height * 3)
    return Self(band: Int(min(100_000, band)),
                quartersRemaining: Int(min(100_000, runway / viewport.height * 4).rounded(.up)),
                short: proxy.size.height < viewport.height * 1.45)
  }
}

@MainActor
private final class SearchPagingDriver {
  let covers = SearchCoverWarmup()
  var sample = SearchRunway.unknown
  var lastBand: Int?
  private(set) var scope: AnyHashable?
  private var request: Task<Void, Never>?
  private var receipt = UUID()

  func useScope(_ value: AnyHashable) {
    guard scope != value else { return }
    cancel()
    scope = value
    resetRunway()
  }

  func resetRunway() {
    lastBand = nil
    sample = .unknown
  }

  func cancel() {
    receipt = UUID()
    request?.cancel()
    request = nil
    covers.discard()
  }

  func eligible(_ position: SearchRunway) -> Bool {
    defer { sample = position }
    guard position.band >= 0, position.quartersRemaining <= 9,
          position.band >= sample.band,
          position.band >= 1 || (lastBand == nil && position.short) else { return false }
    return lastBand.map { position.band > $0 } ?? true
  }

  func start(_ read: @escaping @MainActor () async -> Void) {
    guard request == nil else { return }
    receipt = UUID()
    let id = receipt
    lastBand = max(0, sample.band)
    request = Task { @MainActor [weak self] in
      defer { if self?.receipt == id { self?.request = nil } }
      guard !Task.isCancelled else { return }
      await read()
    }
  }
}

struct PagedFeedView<Source: Hashable, Item: Identifiable & Sendable, Content: View, Header: View>: View {
  @Environment(SessionStore.self) private var session
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  @Environment(AppPreferences.self) private var preferences
  @Environment(\.homeRecommendations) private var home
  @AppStorage("discover.relatedAfterHeart.v1") private var offersRelated = true
  @Environment(DownloadStore.self) private var downloads
  @Environment(\.dynamicTypeSize) private var typeSize
  @Environment(\.homeTabActive) private var homeSelected
  @Environment(HomeTabInteraction.self) private var interaction: HomeTabInteraction?
  let feed: Source
  let emptyMessage: String
  var contentRevision: Int = 0
  var usesAccount = true
  var partialEmptyMessage: String?
  var fallbackURL: URL?
  var immersive = false
  var searchPagingLane: SearchCoverWarmup.Lane?
  var snapshot: FeedModel<Source, Item>.SnapshotReader? = nil
  let header: () -> Header
  let loadPage: FeedModel<Source, Item>.Loader
  @ViewBuilder let content: ([Item]) -> Content
  private let retainedModel: FeedModel<Source, Item>?
  @State private var temporaryModel = FeedModel<Source, Item>()
  @State private var searchPaging = SearchPagingDriver()
  private var model: FeedModel<Source, Item> { retainedModel ?? temporaryModel }

  init(
    feed: Source, emptyMessage: String, contentRevision: Int = 0, usesAccount: Bool = true,
    partialEmptyMessage: String? = nil, fallbackURL: URL? = nil, immersive: Bool = false,
    searchPagingLane: SearchCoverWarmup.Lane? = nil,
    snapshot: FeedModel<Source, Item>.SnapshotReader? = nil,
    retainedModel: FeedModel<Source, Item>? = nil,
    @ViewBuilder header: @escaping () -> Header = { EmptyView() },
    loadPage: @escaping FeedModel<Source, Item>.Loader, @ViewBuilder content: @escaping ([Item]) -> Content
  ) {
    self.feed = feed
    self.emptyMessage = emptyMessage
    self.contentRevision = contentRevision
    self.usesAccount = usesAccount
    self.partialEmptyMessage = partialEmptyMessage
    self.fallbackURL = fallbackURL
    self.immersive = immersive
    self.searchPagingLane = searchPagingLane
    self.snapshot = snapshot
    self.retainedModel = retainedModel
    self.header = header
    self.loadPage = loadPage
    self.content = content
  }

  private var afterBookmark: (@MainActor (PendingChange) -> Void)? {
    guard model.isCurrent(feed, session: session.revision, contentRevision: contentRevision),
          home, !immersive, offersRelated, session.user != nil,
          (feed as? ArtworkFeed) == .recommendations else { return nil }
    let epoch = model.generation
    let revision = session.revision
    let rules = preferences.filterRevision
    return { [weak model, weak session, weak preferences] change in
      guard let model, let session, let preferences, session.revision == revision,
            preferences.filterRevision == rules else { return }
      model.requestRelated(change, for: epoch, session: session, preferences: preferences)
    }
  }

  private struct FeedIdentity: Hashable {
    let feed: Source
    let session: UUID
    let content: Int
  }

  private var identity: FeedIdentity {
    FeedIdentity(feed: feed, session: session.revision, content: contentRevision)
  }

  private var usesSearchRunway: Bool {
    #if DEBUG && targetEnvironment(simulator)
    if GalleryMotionFixture.searchRunwayBaseline { return false }
    #endif
    return searchPagingLane != nil
  }

  var body: some View {
    let isCurrent = model.isCurrent(feed, session: session.revision, contentRevision: contentRevision)
    let tracksSearch = searchPagingLane != nil
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 12) {
          header()
          if !isCurrent || model.items.isEmpty {
            if !isCurrent || model.isLoading || model.isLoadingMore {
              if retainedModel != nil, !immersive, interaction?.feedback == .refreshing {
                Color.clear.frame(height: 300).accessibilityHidden(true)
              } else {
                ProgressView("加载作品…")
                  .frame(maxWidth: .infinity, minHeight: 300)
              }
            } else if let error = model.error {
              ShaftStatus(title: "加载失败", icon: "wifi.exclamationmark", message: error) {
                Task { await refresh() }
              }
              .frame(minHeight: fallbackURL == nil ? 300 : 200)
              if let fallbackURL {
                Link(destination: fallbackURL) {
                  Label("在 Pixiv 网页中打开", systemImage: "arrow.up.right")
                    .frame(minHeight: 44)
                }
              }
            } else {
              ShaftStatus(
                title: model.cursor != nil ? partialEmptyMessage ?? emptyMessage : emptyMessage,
                icon: "photo.on.rectangle")
                .frame(minHeight: 300)
            }
          } else {
            if let error = model.error {
              ShaftStatus(title: "刷新失败", icon: "arrow.clockwise", message: error) {
                Task { await refresh() }
              }
            }
            content(model.items)
              .environment(\.galleryPureBrowsing, immersive)
              .environment(\.galleryArrivals, model.arrivals)
              .environment(\.galleryRefreshHandoff, retainedModel == nil ? nil : interaction?.covers)
              .environment(\.relatedArtworkIDs, model.relatedIDs)
              .environment(\.galleryBookmarkConfirmation, afterBookmark)
              .environment(\.searchCoverWarmup, usesSearchRunway ? searchPaging.covers : nil)
          }

          if isCurrent && model.isLoadingMore {
            ProgressView("加载下一页…")
              .frame(minHeight: 48)
          } else if isCurrent && model.cursor != nil {
            if let message = model.pagingError {
              Text(message).font(.footnote).foregroundStyle(ShaftTheme.muted)
            }
            Button(model.pagingError == nil ? "加载更多" : "重试下一页",
                   systemImage: model.pagingError == nil ? "arrow.down" : "arrow.clockwise") { nextPage() }
              .buttonStyle(ShaftPrimaryButton())
              .onAppear {
                if !usesSearchRunway, model.pageAddedItems, model.pagingError == nil { nextPage() }
              }
          }
        }
        .padding(.horizontal, immersive ? 4 : 20)
        .padding(.vertical, immersive ? 4 : 12)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
        .id("feed-start")
        .onGeometryChange(for: SearchRunway.self) {
          tracksSearch ? SearchRunway.measure($0) : .unknown
        } action: {
          considerNextSearchPage($0)
        }
        .background {
          if retainedModel != nil, (homeSelected || immersive), let interaction {
            HomeTabTouchReader(interaction: interaction, reduced: reduceMotion,
                               listenToTab: homeSelected && !immersive,
                               inspect: { model.inspectSnapshot() }) {
              Task { await refresh() }
            }
          }
        }
      }
      .accessibilityActions {
        Button("回到顶部") {
          withAnimation(reduceMotion ? nil : .easeOut(duration: 0.28)) { proxy.scrollTo("feed-start", anchor: .top) }
        }
        if retainedModel != nil && homeSelected {
          Button("刷新首页") { Task { await refresh() } }
        }
      }
      .onChange(of: feed) { _, _ in proxy.scrollTo("feed-start", anchor: .top) }
      .onChange(of: homeSelected) { _, active in
        if !active { model.inspectSnapshot() }
      }
      .onDisappear {
        model.inspectSnapshot()
        searchPaging.cancel()
      }
    }
    .background(ShaftTheme.background)
    .refreshable {
      #if DEBUG && targetEnvironment(simulator)
      if retainedModel != nil, GalleryMotionFixture.lifecycleScenario != nil {
        GalleryMotionFixture.note("manualPull", id: session.user?.id ?? 0)
      }
      #endif
      await refresh()
    }
    .task(id: identity) {
      if searchPagingLane != nil { searchPaging.useScope(AnyHashable(identity)) }
      await refresh(automatic: true)
      if !Task.isCancelled { considerNextSearchPage(searchPaging.sample) }
    }
  }

  private func considerNextSearchPage(_ position: SearchRunway) {
    guard searchPagingLane != nil, searchPaging.scope == AnyHashable(identity) else { return }
    let available = searchPaging.eligible(position)
    guard usesSearchRunway, available, model.pagingError == nil, model.pageAddedItems else { return }
    nextPage(ahead: true)
  }

  private func nextPage(ahead: Bool = false) {
    guard model.isCurrent(feed, session: session.revision, contentRevision: contentRevision),
          !model.isLoading, !model.isLoadingMore, let cursor = model.cursor else { return }
    #if DEBUG && targetEnvironment(simulator)
    if GalleryMotionFixture.searchRunway, searchPagingLane != nil {
      GalleryMotionFixture.note(ahead ? "searchAhead" : "searchFooter", id: Int64(model.items.count),
                                x: Double(searchPaging.sample.quartersRemaining) / 4)
    }
    #endif
    guard usesSearchRunway, let lane = searchPagingLane else {
      Task { await model.loadMore(feed, session: session, usesAccount: usesAccount, using: loadPage) }
      return
    }
    let expected = identity
    let token = AnyHashable(expected)
    let policy = preferences.filterRevision
    let requiresEligibility = lane == .eligible
    let route = preferences.imageRoute
    let square = !requiresEligibility && !typeSize.isAccessibilitySize && preferences.galleryLayout == .grid
    searchPaging.start {
      guard searchPaging.scope == token, model.cursor == cursor,
            model.isCurrent(expected.feed, session: expected.session, contentRevision: expected.content),
            session.revision == expected.session, preferences.filterRevision == policy,
            !requiresEligibility || (preferences.showsRestrictedRanking && session.user != nil)
      else { return }
      await model.loadMore(feed, session: session, usesAccount: usesAccount, beforeAppend: { newItems in
        guard !Task.isCancelled, searchPaging.scope == token, session.revision == expected.session,
              preferences.filterRevision == policy, preferences.imageRoute == route,
              !requiresEligibility || (preferences.showsRestrictedRanking && session.user != nil),
              let works = newItems as? [Artwork] else { return }
        let local: Set<Int64> = requiresEligibility ? [] : Set(
          downloads.downloads.lazy.filter { $0.status == .complete }.map(\.id))
        searchPaging.covers.prepare(works, lane: lane, client: session.client,
                                   route: route, square: square, downloaded: local)
      }, using: loadPage)
    }
  }

  private func refresh(automatic: Bool = false) async {
    if !automatic, usesSearchRunway {
      searchPaging.cancel()
      searchPaging.resetRunway()
    }
    let notice = retainedModel != nil ? interaction : nil
    if let notice, !automatic {
      guard notice.feedback != .refreshing, !model.isLoading else { return }
    }
    // Only start the mark inside a genuine first-page read. A re-mounted
    // view which joins an existing request never starts its own indicator.
    var token: UUID?
    let revision = session.revision
    let policy = preferences.filterRevision
    let original = loadPage
    await model.load(
      feed, session: session, contentRevision: contentRevision, snapshot: snapshot,
      usesAccount: usesAccount, automatic: automatic, keepOnRemount: retainedModel != nil
    ) { source, cursor, access in
      if cursor == nil, token == nil, let notice { token = notice.begin(automatic: automatic) }
      do {
        let result = try await original(source, cursor, access)
        if let notice, cursor == nil, session.revision == revision,
           preferences.filterRevision == policy, !Task.isCancelled,
           (!automatic || !model.readingSnapshot),
           let next = result.items as? [Artwork], let prior = model.items as? [Artwork] {
          let complete = Set(downloads.downloads.lazy.filter { $0.status == .complete }.map(\.id))
          let square = preferences.galleryLayout == .grid && !typeSize.isAccessibilitySize && !immersive
          try await notice.beforeApplyingResponse()
          try await notice.covers.prepare(
            next, replacing: prior, in: model.arrivals, square: square,
            downloaded: complete, client: session.client, route: preferences.imageRoute,
            manual: !automatic, oldRelated: model.relatedIDs)
        }
        try await notice?.beforeApplyingResponse()
        return result
      } catch {
        try await notice?.beforeApplyingResponse()
        throw error
      }
    }
    if let token, let notice {
      notice.finish(token, success: model.error == nil && !model.snapshotReadFailed,
                    automatic: automatic, held: model.deferredHomeChange)
    }
  }
}

private struct GalleryPureBrowsingKey: EnvironmentKey {
  static let defaultValue = false
}

private struct GalleryArrivalKey: EnvironmentKey {
  static let defaultValue: ArtworkArrivalQueue? = nil
}

extension EnvironmentValues {
  var galleryPureBrowsing: Bool {
    get { self[GalleryPureBrowsingKey.self] }
    set { self[GalleryPureBrowsingKey.self] = newValue }
  }

  var galleryArrivals: ArtworkArrivalQueue? {
    get { self[GalleryArrivalKey.self] }
    set { self[GalleryArrivalKey.self] = newValue }
  }
}

struct WorkTagsView: View {
  @Environment(SearchLibrary.self) private var history
  @Environment(TagSynonymStore.self) private var synonyms
  let tags: [String]
  var translations: [String: [String]]? = nil
  var novel = false

  private var scope: SearchScope { novel ? .novel : .artwork }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      tagLinks
      let matched = synonyms.matches(tags: tags, translations: translations)
      if !matched.isEmpty {
        DisclosureGroup("同义标签") {
          VStack(alignment: .leading, spacing: 12) {
            ForEach(matched) { target in
              VStack(alignment: .leading, spacing: 4) {
                NavigationLink(target.name) { TagSearchResults(tag: target.name, novel: novel) }
                  .font(.subheadline.weight(.semibold))
                ForEach(target.synonyms) { alias in
                  Text(alias.remark.map { "\(alias.name) · \($0)" } ?? alias.name)
                    .font(.caption).foregroundStyle(ShaftTheme.muted)
                }
              }
              .frame(maxWidth: .infinity, alignment: .leading)
            }
          }
          .padding(.top, 8)
        }
        .font(.subheadline)
      }
    }
  }

  private var tagLinks: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 8) {
        ForEach(tags.indices, id: \.self) { index in
          let tag = tags[index]
          NavigationLink {
            TagSearchResults(tag: tag, novel: novel)
          } label: {
            Text("#" + tag)
              .font(.subheadline)
              .lineLimit(1)
              .padding(.horizontal, 12)
              .frame(minHeight: 44)
              .background(ShaftTheme.surface, in: Capsule())
          }
          .buttonStyle(.plain)
          .contextMenu {
            let stored = history.entries(in: scope).first { $0.text == tag }
            Button(stored?.pinned == true ? "取消置顶标签" : "置顶标签") {
              history.toggleTag(tag, translation: translations?[tag]?.first, in: scope)
            }
          }
        }
      }
    }
    .scrollIndicators(.hidden)
  }
}

struct TagSearchResults: View {
  let tag: String
  let novel: Bool

  var body: some View {
    Group {
      if novel {
        NovelFeedView(feed: .search(tag, options: exactTagOptions), emptyMessage: "没有带此标签的小说。")
      } else {
        ArtworkFeedView(feed: .search(tag, options: exactTagOptions), emptyMessage: "没有带此标签的作品。")
      }
    }
    .navigationTitle("#" + tag)
  }

  private var exactTagOptions: SearchOptions {
    var settings = SearchOptions()
    settings.match = .exactTag
    return settings
  }
}
