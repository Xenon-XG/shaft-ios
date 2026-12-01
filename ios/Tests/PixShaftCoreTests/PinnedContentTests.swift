import Foundation
import Testing

@testable import PixShaftCore

#if canImport(FoundationXML)
  import FoundationXML
#endif

@Test func pinnedContentFiltersAcrossNamesTranslationsAndArtistIDs() throws {
  let data = Data("""
    {"pinnedUserEntityList":[{"id":4321,"json":"{\\"id\\":4321,\\"name\\":\\"ミク Studio\\",\\"account\\":\\"@Notes\\"}",
    "entityType":2,"recordType":9,"updatedTime":1234}]}
    """.utf8)
  let artists = try PinnedArtistsBackup.restore(data, into: [])
  #expect(try PinnedArtistsBackup.restore(PinnedArtistsBackup.export(artists), into: []) == artists)

  let content = PinnedContent(searches: [
    "artwork": [RememberedSearch(text: "ｶﾀｶﾅ", pinned: true, exactTag: true, tagTranslation: "片假名")],
    "novel": [RememberedSearch(text: "ｶﾀｶﾅ", pinned: true)],
    "artist": [RememberedSearch(text: "Studio 参考", pinned: false)],
  ], artists: artists)
  #expect(content.tags.count == 2)
  #expect(Set(content.tags.map(\.id)).count == 2)
  #expect(content.filtered(by: "かたかな　片假名").tags.map(\.scope) == [.artwork])
  #expect(content.filtered(by: "みく ＮＯＴＥＳ ４３２１").artists.map(\.id) == [4321])
  #expect(content.filtered(by: "studio 参考").history.count == 1)
  #expect(content.filtered(by: "studio missing").history.isEmpty)
}

@Test func pinnedContentExportsOnlySelectedCategoriesAndEscapesXMLAttributes() throws {
  let date = Date(timeIntervalSince1970: 1)
  let oldEntries = try JSONDecoder().decode([RememberedSearch].self, from: Data("""
    [{"text":"classic & tag","pinned":true}]
    """.utf8))
  #expect(oldEntries.first?.updatedAt == nil)
  #expect(oldEntries.first?.exactTag == nil)

  let content = PinnedContent(searches: [
    "artwork": oldEntries + [RememberedSearch(text: "A < \"B\"\n🐱", pinned: true, tagTranslation: "猫", updatedAt: date)],
    "novel": [RememberedSearch(text: "123", pinned: false, updatedAt: date)],
  ], artists: [])
  let text = content.filtered(by: "猫").formatted(as: .text, categories: [.tags])
  #expect(text == "A < \"B\" 🐱  (猫)")
  let xml = content.formatted(as: .xml, categories: [.tags, .history], exportedAt: date)
  #expect(XMLParser(data: Data(xml.utf8)).parse())
  #expect(xml.contains("A &lt; &quot;B&quot;&#10;🐱"))
  #expect(xml.contains("translated_name=\"猫\""))
  #expect(xml.contains("updated_at=\"1970-01-01T00:00:01Z\""))
  #expect(xml.contains("type=\"novel_id\" scope=\"novel\""))
  #expect(!xml.contains("<pinned_users"))
}
