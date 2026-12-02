import Foundation
import Observation
import PixShaftCore
import SwiftUI

@MainActor
@Observable
final class ReadingStatisticsStore {
  private(set) var statistics = ReadingStatistics()
  private(set) var failure: String?
  private let file = URL.applicationSupportDirectory.appending(path: "PixShaft/ReadingStatistics.json")
  private var loaded = false
  private var dirty = false

  init() {
    do { try load() } catch { failure = error.localizedDescription }
  }

  func record(_ point: ReadingPoint, furthest: Double, seconds: Double, changes: Int, opened: Bool) {
    do {
      try load()
      statistics.add(point, furthest: furthest, seconds: seconds, changes: changes, opened: opened, endingAt: .now)
      dirty = true
      retrySave()
    } catch {
      failure = error.localizedDescription
    }
  }

  func retrySave() {
    do {
      try load()
      if dirty {
        try save(statistics)
        dirty = false
      }
      failure = nil
    } catch {
      failure = error.localizedDescription
    }
  }

  func clear() {
    do {
      let empty = ReadingStatistics()
      try save(empty)
      statistics = empty
      dirty = false
      loaded = true
      failure = nil
    } catch {
      failure = error.localizedDescription
    }
  }

  private func load() throws {
    guard !loaded else { return }
    do {
      statistics = try JSONDecoder().decode(ReadingStatistics.self, from: Data(contentsOf: file))
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      statistics = ReadingStatistics()
    }
    loaded = true
  }

  private func save(_ next: ReadingStatistics) throws {
    try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try JSONEncoder().encode(next).write(to: file, options: .atomic)
  }
}

@MainActor
struct RecordReadingStatistics: ViewModifier {
  @Environment(ReadingStatisticsStore.self) private var store
  @Environment(\.scenePhase) private var phase
  @AppStorage("recordBrowsingHistory.v1") private var recordingEnabled = true
  let point: ReadingPoint?
  @State private var visible = false
  @State private var running: Session?
  @State private var lastOpened: String?

  private struct Session {
    var point: ReadingPoint
    var started: ContinuousClock.Instant
    var furthest: Double
    var changes = 0
    var opened: Bool
  }

  private var current: ReadingPoint? {
    visible && phase == .active && recordingEnabled ? point : nil
  }

  func body(content: Content) -> some View {
    content
      .onAppear { visible = true }
      .onDisappear {
        visible = false
        update(nil)
        lastOpened = nil
      }
      .onChange(of: current, initial: true) { _, point in update(point) }
      .task(id: current?.id) {
        guard current != nil else { return }
        while !Task.isCancelled {
          do { try await Task.sleep(for: .seconds(20)) } catch { break }
          flush()
        }
      }
  }

  private func update(_ point: ReadingPoint?) {
    if running?.point.id != point?.id {
      flush()
      running = nil
    }
    guard let point else { return }
    if var session = running {
      if session.point.position != point.position { session.changes += 1 }
      session.point = point
      session.furthest = max(session.furthest, point.fraction)
      running = session
    } else {
      running = Session(point: point, started: .now, furthest: point.fraction, opened: lastOpened != point.id)
      lastOpened = point.id
    }
  }

  private func flush() {
    guard var session = running else { return }
    let now = ContinuousClock.now
    let elapsed = session.started.duration(to: now).components
    let seconds = Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    store.record(session.point, furthest: session.furthest, seconds: seconds, changes: session.changes, opened: session.opened)
    session.started = now
    session.changes = 0
    session.opened = false
    running = session
  }
}

struct ReadingStatisticsView: View {
  @Environment(ReadingStatisticsStore.self) private var store
  @Environment(NovelLibraryStore.self) private var library
  @State private var confirmingClear = false

  private var sortedEntries: [ReadingStatistics.Entry] {
    store.statistics.entries.values.sorted { $0.lastRead > $1.lastRead }
  }

  var body: some View {
    List {
      if let failure = store.failure {
        Section {
          ShaftStatus(title: "阅读统计保存失败", icon: "externaldrive.badge.exclamationmark", message: failure) {
            store.retrySave()
          }
        }
      }
      if sortedEntries.isEmpty {
        ContentUnavailableView(
          "暂无阅读统计", systemImage: "chart.bar",
          description: Text("打开小说或漫画阅读器后，应用会统计前台阅读时长。"))
      } else {
        totals
        recentDays
        Section("最近阅读") {
          ForEach(sortedEntries) { entry in entryRow(entry) }
        }
      }
    }
    .navigationTitle("阅读统计")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button(role: .destructive) {
            confirmingClear = true
          } label: {
            Label("清空统计", systemImage: "trash")
          }
        } label: {
          Label("阅读统计选项", systemImage: "ellipsis.circle")
        }
        .disabled(sortedEntries.isEmpty && store.failure == nil)
      }
    }
    .confirmationDialog("清空本机阅读统计？", isPresented: $confirmingClear, titleVisibility: .visible) {
      Button("清空统计", role: .destructive) { store.clear() }
    }
  }

  private var totals: some View {
    Section("累计") {
      let values = Array(store.statistics.entries.values)
      LabeledContent("小说阅读时长", value: duration(values.filter { $0.point.kind == .novel }.reduce(0) { $0 + $1.seconds }))
      LabeledContent("漫画阅读时长", value: duration(values.filter { $0.point.kind == .manga }.reduce(0) { $0 + $1.seconds }))
      LabeledContent("读过的作品", value: values.count.formatted())
    }
  }

  private var recentDays: some View {
    Section("最近 7 天") {
      let calendar = Calendar.current
      let today = calendar.startOfDay(for: .now)
      ForEach(0..<7) { offset in
        if let date = calendar.date(byAdding: .day, value: -offset, to: today) {
          let seconds = store.statistics.days[ReadingStatistics.dayKey(at: date, calendar: calendar)]?.seconds ?? 0
          LabeledContent(offset == 0 ? "今天" : date.formatted(.dateTime.month().day()), value: duration(seconds))
        }
      }
    }
  }

  @ViewBuilder private func entryRow(_ entry: ReadingStatistics.Entry) -> some View {
    let point = entry.point
    if let id = point.pixivID {
      switch point.kind {
      case .novel:
        NavigationLink(value: NovelRoute.id(id)) { summary(entry) }
      case .manga:
        NavigationLink(value: ArtworkRoute.id(id)) { summary(entry) }
      }
    } else if let book = library.entries.first(where: { $0.id == point.key }) {
      NavigationLink { NovelReaderView(source: .stored(book)) } label: { summary(entry) }
    } else {
      summary(entry)
    }
  }

  private func summary(_ entry: ReadingStatistics.Entry) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      Label(entry.point.title, systemImage: entry.point.kind == .novel ? "book" : "book.pages")
        .font(.headline)
      Text("\(duration(entry.seconds)) · \(entry.opens) 次打开 · \(entry.changes) 次切换")
        .font(.caption).foregroundStyle(.secondary)
      ProgressView(value: entry.furthest) {
        Text("最远进度 \(entry.furthest.formatted(.percent.precision(.fractionLength(0))))")
          .font(.caption)
      }
    }
    .padding(.vertical, 5)
  }

  private func duration(_ seconds: Double) -> String {
    let whole = max(0, Int(seconds.rounded()))
    if whole < 60 { return "\(whole) 秒" }
    let minutes = whole / 60
    if minutes < 60 { return "\(minutes) 分钟" }
    return "\(minutes / 60) 小时 \(minutes % 60) 分钟"
  }
}
