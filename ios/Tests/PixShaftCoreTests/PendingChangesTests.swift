import Foundation
import Testing

@testable import PixShaftCore

@Test func lastAccountIntentSurvivesRelaunchAndEarlierAcknowledgment() async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let queue = PendingChanges(directory: directory)
  let followed = PendingChange(kind: .artistFollow, targetID: 17, enabled: true, privately: true)
  let cancelled = PendingChange(kind: .artistFollow, targetID: 17, enabled: false)
  let bookmark = PendingChange(kind: .novelBookmark, targetID: 17, enabled: true)
  try await queue.enqueue(followed, accountID: 2)
  try await queue.enqueue(followed, accountID: 3)
  try await queue.enqueue(bookmark, accountID: 2)
  try await queue.enqueue(cancelled, accountID: 2)
  try await queue.remove(followed.id, accountID: 2)

  let reopened = PendingChanges(directory: directory)
  #expect(try await reopened.list(accountID: 2) == [bookmark, cancelled])
  #expect(try await reopened.list(accountID: 3) == [followed])
  try await reopened.setFailure("Retry later", id: bookmark.id, accountID: 2)
  #expect(try await reopened.list(accountID: 2).first?.failure == "Retry later")
  try await reopened.setFailure(nil, id: bookmark.id, accountID: 2)
  #expect(try await reopened.list(accountID: 2).first?.failure == nil)
  try await reopened.removeAll(accountID: 2)
  #expect(try await reopened.list(accountID: 2).isEmpty)
  #expect(try await reopened.list(accountID: 3) == [followed])
}

@Test func bulkQueueUpdatesAreAtomicAndKeepTheNewestIntentPerAccount() async throws {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: directory) }
  let queue = PendingChanges(directory: directory)
  let old = PendingChange(kind: .artworkBookmark, targetID: 7, enabled: true)
  let newer = PendingChange(kind: .artworkBookmark, targetID: 7, enabled: false, onlyIfNeeded: true)
  let novel = PendingChange(kind: .novelBookmark, targetID: 7, enabled: true, onlyIfNeeded: true)
  let bad = PendingChange(kind: .novelBookmark, targetID: 0, enabled: true)
  try await queue.enqueue(old, accountID: 4)
  try await queue.enqueue(old, accountID: 9)
  await #expect(throws: PixivError.invalidURL) {
    _ = try await queue.enqueue([newer, bad], accountID: 4)
  }
  #expect(try await queue.list(accountID: 4) == [old])
  let updated = try await queue.enqueue([old, novel, newer], accountID: 4)
  #expect(updated == [novel, newer])
  let reopened = PendingChanges(directory: directory)
  #expect(try await reopened.list(accountID: 4) == updated)
  #expect(try await reopened.list(accountID: 9) == [old])
}
