import Foundation
import Testing
@testable import PixShaftCore

@Test func widgetsOpenTheirFeedOrTheSelectedWork() {
  for source in [WidgetArtworkSource.rankings, .recommendations] {
    #expect(WidgetArtworkSource(browseURL: source.browseURL) == source)
    #expect(PixivWorkLink(url: source.workURL(id: 98765)) == .artwork(98765))
    #expect(source.workURL(id: 0) == source.browseURL)
  }
  for value in ["https://browse/rankings", "pixshaft://browse/unknown",
                "pixshaft://browse/stuff/rankings", "pixshaft://browse/rankings?account=1"] {
    #expect(WidgetArtworkSource(browseURL: URL(string: value)!) == nil)
  }
}
