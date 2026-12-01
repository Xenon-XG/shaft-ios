import Foundation
import ZIPFoundation

enum DownloadArchive {
  static func folder(for item: ArtworkDownload) -> String {
    safeName("\(item.id) - \(item.title)", fallback: "pixiv-\(item.id)")
  }

  static func names(for item: ArtworkDownload, files: [URL], template: String) -> [String] {
    var used = Set<String>()
    return files.enumerated().map { index, file in
      let page = String(index + 1)
      let values = [
        "id": String(item.id), "title": item.title, "artist": item.creator, "page": page,
      ]
      let raw = render(template, values: values)
      let stem = safeName(raw, fallback: "pixiv-\(item.id)-p\(page)")
      let ext = file.pathExtension.lowercased()
      var name = stem + "." + ext
      var number = 2
      while !used.insert(name.lowercased()).inserted {
        name = stem + "-\(number)." + ext
        number += 1
      }
      return name
    }
  }

  static func add(
    _ item: ArtworkDownload, images: [URL], template: String, captions: Bool,
    to archive: Archive
  ) throws {
    let folder = folder(for: item)
    for (name, url) in zip(names(for: item, files: images, template: template), images) {
      try Task.checkCancellation()
      try archive.addEntry(with: folder + "/" + name, fileURL: url)
    }
    if captions {
      let data = captionData(for: item)
      try archive.addEntry(
        with: folder + "/caption.txt", type: .file, uncompressedSize: Int64(data.count)
      ) { offset, length in
        try Task.checkCancellation()
        let start = Int(offset)
        return data.subdata(in: start..<(start + length))
      }
    }
  }

  static func copyToFolder(
    _ item: ArtworkDownload, images: [URL], template: String, captions: Bool, inside parent: URL
  ) throws {
    let directory = parent.appending(path: folder(for: item), directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    for (name, source) in zip(names(for: item, files: images, template: template), images) {
      try Task.checkCancellation()
      try FileManager.default.copyItem(at: source, to: directory.appending(path: name))
    }
    if captions {
      try Task.checkCancellation()
      try captionData(for: item).write(to: directory.appending(path: "caption.txt"), options: .atomic)
    }
  }

  private static func captionData(for item: ArtworkDownload) -> Data {
    let lines = [
      item.title, item.creator, "https://www.pixiv.net/artworks/\(item.id)",
      item.caption?.plainPixivCaption,
    ].compactMap { $0 }.filter { !$0.isEmpty }
    return Data((lines.joined(separator: "\n\n") + "\n").utf8)
  }

  private static func render(_ template: String, values: [String: String]) -> String {
    let parts = template.split(separator: "{", omittingEmptySubsequences: false)
    guard let first = parts.first else { return "" }
    return parts.dropFirst().reduce(into: String(first)) { output, part in
      let fields = part.split(separator: "}", maxSplits: 1, omittingEmptySubsequences: false)
      if fields.count == 2, let value = values[String(fields[0])] {
        output += value
        output += fields[1]
      } else {
        output += "{"
        output += part
      }
    }
  }

  private static func safeName(_ name: String, fallback: String) -> String {
    let forbidden = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "/\\:*?\"<>|"))
    let trimmed = name.components(separatedBy: forbidden).joined(separator: "-")
      .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    var output = ""
    var remaining = 180
    for character in trimmed {
      let size = String(character).utf8.count
      guard size <= remaining else { break }
      output.append(character)
      remaining -= size
    }
    return output.isEmpty ? fallback : output
  }
}
