import Foundation

public enum DownloadFilter: CaseIterable, Sendable {
  case all, active, paused, failed, complete

  public func includes(_ status: ArtworkDownload.Status) -> Bool {
    switch self {
    case .all: true
    case .active: status == .downloading || status == .queued
    case .paused: status == .paused
    case .failed: status == .failed
    case .complete: status == .complete
    }
  }
}

public enum DownloadQueueAction: CaseIterable, Sendable {
  case pause, resume, retry

  public var scope: DownloadFilter {
    switch self {
    case .pause: .active
    case .resume: .paused
    case .retry: .failed
    }
  }
}

public struct DownloadQueueResults: Sendable {
  public let items: [ArtworkDownload]
  public let restrictedIDs: Set<Int64>?
  private let matches: [ArtworkDownload]

  public init(downloads: [ArtworkDownload], query: String, filter: DownloadFilter) {
    let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
    matches = term.isEmpty ? downloads : downloads.filter {
      $0.title.localizedStandardContains(term) || $0.creator.localizedStandardContains(term)
        || String($0.id).contains(term)
    }
    items = matches.filter { filter.includes($0.status) }
    restrictedIDs = term.isEmpty && filter == .all ? nil : Set(items.map(\.id))
  }

  public func count(_ filter: DownloadFilter) -> Int {
    matches.lazy.filter { filter.includes($0.status) }.count
  }

  public func targets(for action: DownloadQueueAction) -> Set<Int64> {
    Set(items.lazy.filter { action.scope.includes($0.status) }.map(\.id))
  }

  public var originalLinks: String {
    let listed = items.filter { $0.status != .complete } + items.filter { $0.status == .complete }
    return listed.lazy.flatMap(\.originals).map(\.absoluteString).joined(separator: "\n")
  }
}
