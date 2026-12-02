import XCTest

final class BrowsingUITests: XCTestCase {
  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  @MainActor
  func testDiscoverRankingsAndRememberedGalleryLayout() {
    let app = launch()
    let hero = app.buttons["discover.rankings"]
    XCTAssertTrue(hero.waitForExistence(timeout: 20))
    capture("01-discover", app)
    app.buttons["gallery.options"].tap()
    for mode in ["grid", "justified", "single", "masonry"] {
      let option = app.buttons["gallery.mode.\(mode)"]
      XCTAssertTrue(option.waitForExistence(timeout: 5))
      option.tap()
      XCTAssertTrue(option.isSelected)
    }
    app.buttons["gallery.mode.justified"].tap()
    capture("02-gallery-options", app)
    app.buttons["gallery.done"].tap()
    hero.tap()
    XCTAssertTrue(app.navigationBars["排行榜"].waitForExistence(timeout: 8))
    app.buttons["rankings.date"].tap()
    XCTAssertTrue(app.navigationBars["选择榜单日期"].waitForExistence(timeout: 5))
    app.buttons["完成"].tap()
    capture("03-rankings", app)
    app.terminate()
    app.launch()
    app.buttons["gallery.options"].tap()
    XCTAssertTrue(app.buttons["gallery.mode.justified"].isSelected)
    app.buttons["gallery.mode.masonry"].tap()
    app.buttons["gallery.done"].tap()
  }

  @MainActor
  func testSearchLibraryAndDownloads() {
    let app = launch()
    app.tabBars.buttons["搜索"].tap()
    XCTAssertTrue(app.searchFields.firstMatch.waitForExistence(timeout: 8))
    capture("04-search", app)
    app.buttons["search.artists"].tap()
    XCTAssertTrue(app.navigationBars["搜索画师"].waitForExistence(timeout: 8))
    app.tabBars.buttons["我的"].tap()
    XCTAssertTrue(app.buttons["library.downloads"].waitForExistence(timeout: 8))
    capture("05-library", app)
    app.buttons["library.downloads"].tap()
    XCTAssertTrue(app.navigationBars["下载"].waitForExistence(timeout: 8))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.buttons["library.books"].tap()
    XCTAssertTrue(app.navigationBars["本地书库"].waitForExistence(timeout: 8))
  }

  @MainActor
  func testLibraryWithLargeTextInDarkAppearance() {
    let app = launch(["-AppleInterfaceStyle", "Dark", "-UIPreferredContentSizeCategoryName",
                      "UICTContentSizeCategoryAccessibilityXL"])
    app.tabBars.buttons["我的"].tap()
    let library = app.buttons["library.books"]
    XCTAssertTrue(library.waitForExistence(timeout: 8))
    capture("06-library-large-dark", app)
    library.tap()
    XCTAssertTrue(app.navigationBars["本地书库"].waitForExistence(timeout: 8))
  }

  @MainActor
  private func launch(_ arguments: [String] = []) -> XCUIApplication {
    let app = XCUIApplication()
    app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"] + arguments
    app.launch()
    return app
  }

  @MainActor
  private func capture(_ name: String, _ app: XCUIApplication) {
    let screenshot = XCTAttachment(screenshot: app.screenshot())
    screenshot.name = name
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }
}
