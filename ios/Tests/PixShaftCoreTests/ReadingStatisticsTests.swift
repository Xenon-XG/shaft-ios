import Foundation
import Testing

@testable import PixShaftCore

@Test func readingStatisticsDividesTimeAtLocalMidnightAndKeepsFormatsSeparate() throws {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))
  let nextDay = try #require(calendar.date(from: DateComponents(year: 2026, month: 12, day: 2)))
  let novel = try #require(ReadingPoint(key: "21", kind: .novel, title: "Novel", position: 4, count: 5))
  let manga = try #require(ReadingPoint(key: "21", kind: .manga, title: "Manga", position: 2, count: 5))
  var statistics = ReadingStatistics()
  statistics.add(novel, furthest: 1, seconds: 40, changes: 4, opened: true,
                 endingAt: nextDay.addingTimeInterval(15), calendar: calendar)
  statistics.add(manga, furthest: 0.5, seconds: 10, changes: 2, opened: true,
                 endingAt: nextDay.addingTimeInterval(30), calendar: calendar)
  #expect(statistics.entries.count == 2)
  #expect(statistics.days["2026-12-01"]?.novelSeconds == 25)
  #expect(statistics.days["2026-12-02"]?.novelSeconds == 15)
  #expect(statistics.days["2026-12-02"]?.mangaSeconds == 10)
  #expect(statistics.days["2026-12-02"]?.seconds == 25)
  #expect(statistics.entries[novel.id]?.opens == 1)
  #expect(statistics.entries[manga.id]?.point.position == 2)
}

@Test func readingStatisticsRestoresProgressAndKeepsTheFurthestPointAfterReopening() throws {
  let latest = try #require(ReadingPoint(key: "txt-local", kind: .novel, title: "TXT", position: 2, count: 10))
  let older = try #require(ReadingPoint(key: "txt-local", kind: .novel, title: "TXT", position: 6, count: 10))
  let time = Date(timeIntervalSince1970: 1_500)
  var statistics = ReadingStatistics()
  statistics.add(older, furthest: 1, seconds: 60, changes: 9, opened: true, endingAt: time)
  statistics.add(latest, furthest: latest.fraction, seconds: 30, changes: 1, opened: true, endingAt: time + 100)
  statistics.add(latest, furthest: latest.fraction, seconds: 15, changes: 0, opened: false, endingAt: time + 150)

  let decoded = try JSONDecoder().decode(ReadingStatistics.self, from: JSONEncoder().encode(statistics))
  let entry = try #require(decoded.entries[latest.id])
  #expect(entry.point.position == 2)
  #expect(entry.furthest == 1)
  #expect(entry.seconds == 105)
  #expect(entry.changes == 10)
  #expect(entry.opens == 2)
  #expect(entry.firstRead == time - 60)
  #expect(entry.lastRead == time + 150)
}
