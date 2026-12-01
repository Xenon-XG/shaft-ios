import Foundation
import Testing

@testable import PixShaftCore

@Test func feedSnapshotsSurviveRelaunchAndKeepAccountsAndFeedKindsSeparate() async throws {
  let directory = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }

  let visitor = try #require(ArtworkFeed.recommendations.snapshotKey(accountID: nil))
  let signedIn = try #require(ArtworkFeed.recommendations.snapshotKey(accountID: 42))
  let novels = try #require(NovelFeed.recommendations.snapshotKey(accountID: 42))
  let rank = try #require(ArtworkFeed.ranking(.weekly, category: .manga).snapshotKey(accountID: 42))
  let first = FeedSnapshots(directory: directory)
  await first.save([10, 20], for: visitor)
  await first.save([30], for: signedIn)
  await first.save([40], for: novels)
  await first.save([50], for: rank)

  let reopened = FeedSnapshots(directory: directory)
  #expect(await reopened.load(for: visitor) == [10, 20])
  #expect(await reopened.load(for: signedIn) == [30])
  #expect(await reopened.load(for: novels) == [40])
  #expect(await reopened.load(for: rank) == [50])
  await reopened.remove(accountID: 42)
  #expect(await reopened.load(for: visitor) == [10, 20])
  let removed: [Int] = await reopened.load(for: signedIn)
  #expect(removed.isEmpty)
  #expect(NovelFeed.recommendations.snapshotKey(accountID: nil) == nil)
  #expect(ArtworkFeed.search("cat").snapshotKey(accountID: 42) == nil)
  #expect(ArtworkFeed.ranking(.daily, date: "2021-12-01").snapshotKey(accountID: nil) == nil)
}
