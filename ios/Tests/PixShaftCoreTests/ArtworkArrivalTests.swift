import Testing
@testable import PixShaftCore

@MainActor
struct ArtworkArrivalTests {
  @Test func snapshotsWaitForDecodedPixelsAndNeverReplayOnRebind() {
    let q = ArtworkArrivalQueue()
    q.stage([1, 2, 3], existing: [], batch: .initial)
    #expect(q.take(1, visible: false, reduceMotion: false) == nil)
    #expect(q.contains(1))
    #expect(q.take(1, visible: true, reduceMotion: false)?.sequence == 0)
    q.stage([1, 2, 3], existing: [1, 2, 3], batch: .refresh)
    #expect(q.take(1, visible: true, reduceMotion: false) == nil)
    #expect(q.take(2, visible: true, reduceMotion: false)?.sequence == 1)
    #expect(q.take(2, visible: true, reduceMotion: false) == nil)
    #expect(q.take(3, visible: true, reduceMotion: true) == nil)
    #expect(!q.contains(3))
  }

  @Test func onlyNewIDsReceiveOneCueOnRefreshAndPageAppend() {
    let q = ArtworkArrivalQueue()
    q.stage([2, 3, 4, 4, 5], existing: [1, 2, 3], batch: .refresh)
    #expect(!q.contains(2) && !q.contains(3))
    #expect(q.take(4, visible: true, reduceMotion: false)?.sequence == 0)
    #expect(q.take(5, visible: true, reduceMotion: false)?.sequence == 1)
    q.stage([2, 3, 4, 5], existing: [2, 3, 4, 5], batch: .refresh)
    #expect(!q.contains(4) && !q.contains(5))
    q.stage([5, 6, 7, 7, 8, 9, 10], existing: [2, 3, 4, 5], batch: .nextPage)
    #expect(!q.contains(5) && !q.contains(10))
    #expect(q.take(7, visible: true, reduceMotion: false)?.isPage == true)
    #expect(q.take(7, visible: true, reduceMotion: false) == nil)
    q.stage([2, 3], existing: [2, 3, 4, 5, 6, 7, 8, 9, 10], batch: .refresh)
    #expect(!q.contains(6))
  }

  @Test func coldStartHasBoundedStaggerAndTravel() throws {
    let q = ArtworkArrivalQueue()
    q.stage(Array(1...100), existing: [], batch: .initial)
    let last = try #require(q.take(8, visible: true, reduceMotion: false))
    #expect(last.delay <= 0.225)
    #expect(last.travel(width: 177) > 95)
    #expect(last.travel(width: 900) <= 116)
    #expect(!q.contains(9))
  }
}
