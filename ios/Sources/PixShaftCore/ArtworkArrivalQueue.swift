import Foundation

/// One budget per feed, not per SwiftUI cell. Reuse, scrolling and changing the
/// grid layout must not replay an entrance. This ledger never holds image data.
@MainActor
public final class ArtworkArrivalQueue {
  public enum Batch: Sendable { case initial, refresh, nextPage, related }

  public struct Cue: Sendable, Equatable {
    public let sequence: Int
    public let isPage: Bool

    public let sourceID: Int64?
    fileprivate let stagedAt: TimeInterval
    /// Stale off-screen prefetches show normally, never animate from a long-
    /// gone parent. This only limits the *effect*, not the inserted records.
    public var hasLiveOrigin: Bool {
      sourceID != nil && ProcessInfo.processInfo.systemUptime - stagedAt < 2.8
    }
    public var delay: Double {
      return Double(sequence) * (isPage ? 0.025 : 0.032)
    }
    public var duration: Double { sourceID != nil ? 0.68 : isPage ? 0.38 : 0.48 }
    public func travel(width: Double) -> Double {
      min(isPage ? 64 : 116, width * (isPage ? 0.37 : 0.64))
    }
  }

  private var pending: [Int64: Cue] = [:]
  private var order: [Int64] = []
  private var preparedWaves: [Int64: (batch: TimeInterval, epoch: TimeInterval)] = [:]

  // Keep edge re-entry separate from the one-shot batch ledger. A real
  // return across a viewport edge is not a second page or a second bloom.
  public enum EdgeMotion: Sendable, Equatable {
    case steady, develop, onward, history
  }
  private var observed = Set<Int64>()
  private var leftAt: [Int64: Double] = [:]
  private var travel: Double = 0
  private var lastShift: TimeInterval = -.infinity
  private var towardEnd = true

  public func noteViewportTravel(_ delta: Double, at time: TimeInterval) {
    guard delta.isFinite, abs(delta) >= 0.5 else { return }
    travel += abs(delta)
    towardEnd = delta > 0
    lastShift = time
  }

  /// Decide at the threshold, before the decoder resolves. Loading for five
  /// seconds cannot erase the direction in which the card was uncovered.
  public func crossing(_ id: Int64, edge: Int, at time: TimeInterval) -> EdgeMotion {
    let moving = time >= lastShift && time - lastShift < 0.65
    if observed.contains(id) {
      guard let start = leftAt[id], travel - start >= 88, moving else { return .steady }
    }
    if edge < 0 && (moving || observed.contains(id)) { return .history }
    if edge > 0 || (moving && towardEnd) { return .onward }
    return moving ? .history : .develop
  }

  public func didDisplay(_ id: Int64) {
    observed.insert(id)
    leftAt.removeValue(forKey: id)
  }

  public func didLeave(_ id: Int64) {
    guard observed.contains(id), leftAt[id] == nil else { return }
    leftAt[id] = travel
  }

  public init() {}

  public func stage(_ ids: [Int64], existing: Set<Int64>, batch: Batch, sourceID: Int64? = nil) {
    if batch == .initial || batch == .refresh {
      let retained = Set(ids)
      observed.formIntersection(retained)
      leftAt = leftAt.filter { retained.contains($0.key) }
      order.removeAll { !retained.contains($0) }
      pending = pending.filter { retained.contains($0.key) }
    }
    // Staging a cached snapshot and then an identical response retains the
    // outstanding tickets for slow images, but doesn't reissue consumed ones.
    let timestamp = batch == .related ? ProcessInfo.processInfo.systemUptime : 0
    var ordinal = 0
    for id in ids where !existing.contains(id) && pending[id] == nil {
      pending[id] = Cue(sequence: ordinal, isPage: batch == .nextPage,
                        sourceID: batch == .related ? sourceID : nil, stagedAt: timestamp)
      order.append(id)
      ordinal += 1
      if ordinal == (batch == .related ? 5 : batch == .nextPage ? 4 : 8) { break }
    }
    // Bound outstanding work even during aggressive prefetching.
    while order.count > 16 { pending.removeValue(forKey: order.removeFirst()) }
  }

  public func contains(_ id: Int64) -> Bool { pending[id] != nil }

  /// Only newly inserted children enter hidden. Unrelated feed loads retain
  /// their original placeholders and ordinary tap behaviour.
  public func awaitsSurface(_ id: Int64) -> Bool { pending[id]?.sourceID != nil }

  /// A layout may only make room for a new response, never a returning
  /// offscreen row. Reading this doesn't consume the decoded-cover ticket.
  public func freshRelatedSource(for id: Int64) -> Int64? {
    guard let cue = pending[id], cue.hasLiveOrigin else { return nil }
    return cue.sourceID
  }

  /// An unavailable thumbnail has landed in its failure state. Retrying or
  /// recycling the cell should not resurrect an origin whose time has passed.
  public func settleUnavailableSurface(_ id: Int64) {
    guard awaitsSurface(id) else { return }
    pending.removeValue(forKey: id)
    order.removeAll { $0 == id }
  }

  /// Called by the decoded image layer when it intersects the viewport.
  /// Reduced motion consumes the ticket too, so toggling it later can't replay.
  public func take(_ id: Int64, visible: Bool, reduceMotion: Bool) -> Cue? {
    guard visible, let cue = pending.removeValue(forKey: id) else { return nil }
    order.removeAll { $0 == id }
    guard !reduceMotion else { return nil }
    return cue
  }

  /// Start the stagger only when the decorated layers are ready, not when
  /// the first decoder entered a busy layout pass. A later independently
  /// decoded cluster gets a fresh clock instead of an already expired one.
  public func presentationDelay(_ cue: Cue, now: TimeInterval) -> TimeInterval {
    guard let sourceID = cue.sourceID else { return cue.delay }
    preparedWaves = preparedWaves.filter { now - $0.value.epoch < 0.34 }
    let base: TimeInterval
    if let active = preparedWaves[sourceID], active.batch == cue.stagedAt {
      base = active.epoch
    } else {
      base = now + 0.085
      preparedWaves[sourceID] = (cue.stagedAt, base)
    }
    return max(0.018, base + Double(cue.sequence) * 0.062 - now)
  }
}

/// Source and target are the live artwork planes in one scrolling coordinate
/// space. No device-width assumptions: handles swapped columns, squares,
/// large-type single columns and partially visible cards.
public struct RelatedArtworkPath: Sendable, Equatable {
  public let origin: CGPoint
  public let translation: CGPoint
  public let crossesSeam: Bool
  public let initialScale: CGFloat

  public init?(source: CGRect, target: CGRect) {
    guard !source.isEmpty, !target.isEmpty, !source.isInfinite, !target.isInfinite,
          !source.intersects(target) else { return nil }
    let pad = min(14, min(source.width, source.height) * 0.11)
    let inside = source.insetBy(dx: pad, dy: pad)
    let edge = CGPoint(x: min(inside.maxX, max(inside.minX, target.midX)),
                       y: min(inside.maxY, max(inside.minY, target.midY)))
    let dx = edge.x - target.midX
    let dy = edge.y - target.midY
    let gapX = max(0, abs(dx) - target.width / 2)
    let gapY = max(0, abs(dy) - target.height / 2)
    let near = gapX * gapX + gapY * gapY <= 104 * 104
    crossesSeam = near
    // In a deep row, continue the wave at the closest edge of the new card.
    // A tile must not travel across another work or across several screens.
    let radius = max(abs(dx) / target.width, abs(dy) / target.height)
    let amount = near ? 1 : min(1, 0.46 / max(0.01, radius))
    translation = CGPoint(x: dx * amount, y: dy * amount)
    origin = CGPoint(x: target.midX + dx * amount, y: target.midY + dy * amount)
    initialScale = near ? min(0.28, 56 / max(target.width, target.height)) : 0.36
  }
}
