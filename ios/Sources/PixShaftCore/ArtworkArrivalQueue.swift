import Foundation

/// One budget per feed, not per SwiftUI cell. Reuse, scrolling and changing the
/// grid layout must not replay an entrance. This ledger never holds image data.
@MainActor
public final class ArtworkArrivalQueue {
  public enum Batch: Sendable { case initial, refresh, nextPage, related }

  public struct Cue: Sendable, Equatable {
    public let sequence: Int
    public let isPage: Bool

    public var delay: Double { Double(sequence) * (isPage ? 0.025 : 0.032) }
    public var duration: Double { isPage ? 0.38 : 0.48 }
    public func travel(width: Double) -> Double {
      min(isPage ? 64 : 116, width * (isPage ? 0.37 : 0.64))
    }
  }

  private var pending: [Int64: Cue] = [:]
  private var order: [Int64] = []

  public init() {}

  public func stage(_ ids: [Int64], existing: Set<Int64>, batch: Batch) {
    if batch == .initial || batch == .refresh {
      let retained = Set(ids)
      order.removeAll { !retained.contains($0) }
      pending = pending.filter { retained.contains($0.key) }
    }
    // Staging a cached snapshot and then an identical response retains the
    // outstanding tickets for slow images, but doesn't reissue consumed ones.
    var ordinal = 0
    for id in ids where !existing.contains(id) && pending[id] == nil {
      pending[id] = Cue(sequence: ordinal, isPage: batch == .nextPage || batch == .related)
      order.append(id)
      ordinal += 1
      if ordinal == (batch == .related ? 5 : batch == .nextPage ? 4 : 8) { break }
    }
    // Bound outstanding work even during aggressive prefetching.
    while order.count > 16 { pending.removeValue(forKey: order.removeFirst()) }
  }

  public func contains(_ id: Int64) -> Bool { pending[id] != nil }

  /// Called by the decoded image layer when it intersects the viewport.
  /// Reduced motion consumes the ticket too, so toggling it later can't replay.
  public func take(_ id: Int64, visible: Bool, reduceMotion: Bool) -> Cue? {
    guard visible, let cue = pending.removeValue(forKey: id) else { return nil }
    order.removeAll { $0 == id }
    return reduceMotion ? nil : cue
  }
}
