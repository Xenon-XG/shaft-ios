import Testing

@testable import PixShaftCore

@Test func novelSpeechReadsChapterAndRubyWhileSkippingImagesAndJumpMarkup() throws {
  let novel = NovelDocument(text: """
    Skip this introduction.
    [chapter:第二章]
    [[rb:星>ほし]] [[jumpuri:visible label>https://example.test/]]
    [newpage][jump:1][uploadedimage:10][pixivimage:22-2]
    最後。
    """)
  let blocks = novel.blocks(pixivMarkup: true)
  let chapter = try #require(blocks.first { $0.content == .chapter("第二章") })
  let text = NovelSpeechText.segments(from: blocks, startingAt: chapter.id)
  #expect(text.map(\.text) == ["第二章", "ほし visible label", "最後。"])
  #expect(text.first?.blockID == chapter.id)
  #expect(text.allSatisfy { $0.blockID >= chapter.id })
}

@Test func novelSpeechSplitsLongParagraphsAtBoundariesWithoutBreakingGraphemes() {
  let lines = NovelDocument(text: "abcde!fghijklm 🧑🏽‍🎨😺")
  let blocks = lines.blocks(pixivMarkup: false)
  let text = NovelSpeechText.segments(from: blocks, startingAt: 0, maxCharacters: 9)
  #expect(text.map(\.text) == ["abcde!", "fghijklm", "🧑🏽‍🎨😺"])
  #expect(Set(text.map(\.blockID)).count == 1)
  #expect(text.allSatisfy { $0.text.count <= 9 })
}
