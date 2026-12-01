import Foundation
import Testing

@testable import PixShaftCore

@Test func synonymImportMergesTargetsAndMatchesWholeTranslatedTags() throws {
  let original = TagSynonymDictionary(targets: [
    .init(name: "Artist", synonyms: [.init(name: "Existing Alias", remark: "Keep this note")]),
  ])
  let imported = try TagSynonymDictionary.read(Data(
    #"""
    {"version":1,"targets":[
      {"name":" artist ","synonyms":[{"name":" ARTIST "},{"name":"existing alias"},
        {"name":" High School Girl ","remark":" note "}]},
      {"name":"Other","synonyms":[{"name":"HIGH SCHOOL GIRL"}]},
      {"name":"broken target","synonyms":[]},
      {"name":null,"synonyms":null}
    ]}
    """#.utf8))
  let merged = original.merging(imported)
  #expect(merged.targets.map(\.name) == ["Artist", "Other"])
  #expect(merged.targets.first?.synonyms.map(\.remark) == ["Keep this note", "note"])
  #expect(merged.matching(["High", "School", "Girl"]).isEmpty)
  #expect(merged.matching(["日本語"], translations: ["日本語": ["high school girl"]]).map(\.name)
    == ["Artist", "Other"])
  #expect(merged.matching([" aRtIsT "]).map(\.name) == ["Artist"])
  #expect(try TagSynonymDictionary.read(merged.encoded()).targets == merged.targets)
}

@Test func builtinSynonymResourceLoadsUpstreamAliasGroups() throws {
  let dictionary = try TagSynonymDictionary.bundled()
  #expect(dictionary.matching(["Blue Archive"]).contains { $0.name == "碧蓝档案" })
}

@Test func workDetailsKeepTranslationsInBothApiFormats() throws {
  let web = try JSONDecoder().decode(WebDetail.self, from: Data(
    #"""
    {"illustTitle":"Test","xRestrict":0,"urls":{"regular":"https://i.pximg.net/image.jpg"},
      "tags":{"tags":[{"tag":"空","translation":{"en":"sky","zh":"天空"}}]}}
    """#.utf8))
  let artwork = try #require(web.artwork(id: 123))
  #expect(artwork.tags == ["空"])
  #expect(artwork.tagTranslations == ["空": ["sky", "天空"]])
  let app = try JSONDecoder().decode(AppNovel.self, from: Data(
    #"{"id":123,"title":"Test","tags":[{"name":"空","translated_name":"sky"}]}"#.utf8))
  #expect(app.novel?.tags == ["空"])
  #expect(app.novel?.tagTranslations == ["空": ["sky"]])
}
