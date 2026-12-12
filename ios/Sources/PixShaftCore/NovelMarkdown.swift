import Foundation

public enum NovelMarkdown {
  public static func encode(
    title: String, creator: String, pixivID: Int64?, blocks: [NovelBlock], imageURLs: [String: URL]
  ) throws -> Data {
    var markdown = "# \(escape(title.isEmpty ? "小说" : title))\n\n"
    if !creator.isEmpty { markdown += "**作者**　\(escape(creator))\n\n" }
    if let pixivID {
      markdown += "[在 Pixiv 阅读](\(Novel.pixivURL(id: pixivID).absoluteString))\n\n"
    }
    for block in blocks {
      try Task.checkCancellation()
      switch block.content {
      case .chapter(let title):
        markdown += "## \(escape(title))"
      case .pageBreak:
        markdown += "---"
      case .jump(let number):
        markdown += "↪ 第 \(number) 页"
      case .paragraph(let parts):
        for part in parts {
          if case .link(let label, let url) = part {
            markdown += "[\(escape(label))](<\(url.absoluteString)>)"
          } else {
            markdown += escape(part.readerText)
          }
        }
      case .uploadedImage(let id):
        if let url = imageURLs[id], url.pixivImage != nil {
          markdown += "![小说插图 \(id)](<\(url.absoluteString)>)"
        } else {
          markdown += "（插图暂不可用）"
        }
      case .artwork(let id, let page):
        markdown += "[Pixiv 插图 \(id) · 第 \(page) 张](https://www.pixiv.net/artworks/\(id))"
      }
      markdown += "\n\n"
    }
    return Data(markdown.utf8)
  }

  private static func escape(_ text: String) -> String {
    var result = ""
    result.reserveCapacity(text.utf8.count)
    for character in text {
      switch character {
      case "\\", "`", "*", "_", "#", "[", "]", "<", ">", "~", "|", "&":
        result.append("\\")
      case ".", ")", "-", "+":
        if result.allSatisfy(\.isNumber) { result.append("\\") }
      default:
        break
      }
      result.append(character)
    }
    return result
  }
}
