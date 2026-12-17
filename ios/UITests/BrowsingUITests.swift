import XCTest
import UIKit

final class BrowsingUITests: XCTestCase {
  private let offlineArtworkID: Int64 = 7_000_000_000_001

  override func setUpWithError() throws {
    continueAfterFailure = false
  }

  private func requireReading() throws {
    guard ProcessInfo.processInfo.environment["EXPECT_READING_FLOW"] == "1" else {
      throw XCTSkip("The dedicated simulator records the authenticated-free reading fixture.")
    }
  }

  @MainActor
  private func glide(_ app: XCUIApplication, _ a: CGFloat, _ b: CGFloat) {
    let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: a))
    let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: b))
    from.press(forDuration: 0.055, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.18)
  }

  @MainActor
  func testAutomaticHomeUsesTheActualCacheAndOneHandoff() async throws {
    try requireReading()
    let app = launch(homeLifecycleArgs("autocache", lock: false))
    let old = app.buttons["artwork-37"]
    let notice = app.descendants(matching: .any)["home.refresh.active"]
    XCTAssertTrue(old.waitForExistence(timeout: 20))
    XCTAssertTrue(notice.waitForExistence(timeout: 8))
    XCTAssertEqual(notice.frame.midX, app.frame.midX, accuracy: 1.0)
    let center = old.frame.midX
    try await Task.sleep(for: .milliseconds(950))
    capture("29a-cache-visible", app)
    XCTAssertTrue(app.buttons["artwork-25"].waitForExistence(timeout: 22), app.debugDescription)
    XCTAssertTrue(app.buttons["artwork-26"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.buttons["artwork-25"].frame.midX, center, accuracy: 1)
    XCTAssertFalse(old.exists)
    XCTAssertFalse(notice.exists)
    try await Task.sleep(for: .milliseconds(1150))
    capture("29b-cache-settled", app)
    app.terminate()
  }

  @MainActor
  func testCachedArtworkTapKeepsExactWorkThroughZoomAndBack() async throws {
    try requireReading()
    let app = launch(homeLifecycleArgs("readcache", lock: false))
    let old = app.buttons["artwork-37"]
    XCTAssertTrue(old.waitForExistence(timeout: 20))
    try await Task.sleep(for: .milliseconds(1650))
    let before = old.frame
    XCTAssertTrue(old.isHittable)
    capture("29c-cached-origin", app)
    old.tap()
    let detail = app.navigationBars["作品"]
    XCTAssertTrue(detail.waitForExistence(timeout: 16), app.debugDescription)
    XCTAssertTrue(app.buttons["artwork.preview"].waitForExistence(timeout: 10))
    capture("29d-opened-cache", app)
    try await Task.sleep(for: .milliseconds(3750))
    XCTAssertTrue(app.buttons["artwork.preview"].isHittable)
    capture("29e-high-resolution", app)
    detail.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(old.waitForExistence(timeout: 15))
    try await Task.sleep(for: .milliseconds(650))
    XCTAssertTrue(old.isHittable)
    XCTAssertEqual(old.frame.minX, before.minX, accuracy: 1)
    XCTAssertEqual(old.frame.minY, before.minY, accuracy: 1)
    XCTAssertFalse(app.buttons["artwork-25"].exists)
    // An AX Button can be hittable at the correct y even if the backing
    // image is still hidden. Check the actual blue mountain on the source.
    let returned = app.screenshot()
    let ridge = before.minY + before.width * 0.85
    XCTAssertTrue(postcardBand(in: returned, y: ridge, screenWidth: app.frame.width),
                  "The original cached picture must be visible before any scroll or refresh")
    capture("29f-exact-origin", app)
    app.tabBars.buttons["我的"].tap()
    app.tabBars.buttons["首页"].tap()
    XCTAssertTrue(old.waitForExistence(timeout: 12))
    try await Task.sleep(for: .milliseconds(650))
    XCTAssertTrue(postcardBand(in: app.screenshot(), y: ridge, screenWidth: app.frame.width))
    capture("29j-tab-origin", app)
    pullHomeRefresh(app)
    XCTAssertTrue(app.buttons["artwork-25"].waitForExistence(timeout: 18), app.debugDescription)
    XCTAssertFalse(old.exists)
    capture("29g-manual-update", app)
    app.terminate()
  }

  @MainActor
  func testScrollAndFailureNeverReplaceTheActiveSnapshot() async throws {
    try requireReading()
    let reading = launch(homeLifecycleArgs("scrollcache", lock: false))
    XCTAssertTrue(reading.buttons["artwork-37"].waitForExistence(timeout: 20))
    try await Task.sleep(for: .milliseconds(1050))
    glide(reading, 0.76, 0.27)
    try await Task.sleep(for: .milliseconds(650))
    let anchor = reading.buttons["artwork-42"]
    XCTAssertTrue(anchor.waitForExistence(timeout: 10))
    let y = anchor.frame.minY
    try await Task.sleep(for: .seconds(2))
    XCTAssertEqual(anchor.frame.minY, y, accuracy: 2)
    XCTAssertTrue(anchor.isHittable)
    XCTAssertFalse(reading.buttons["artwork-25"].exists)
    capture("29h-cache-held-while-reading", reading)
    reading.terminate()

    let same = launch(homeLifecycleArgs("samecache", lock: false))
    XCTAssertTrue(same.buttons["artwork-37"].waitForExistence(timeout: 20))
    try await Task.sleep(for: .milliseconds(1050))
    glide(same, 0.76, 0.27)
    try await Task.sleep(for: .seconds(2))
    let continued = same.buttons["artwork-53"]
    for _ in 0..<5 {
      if continued.exists && continued.isHittable { break }
      glide(same, 0.74, 0.23)
    }
    XCTAssertTrue(continued.waitForExistence(timeout: 12))
    same.terminate()

    let failed = launch(homeLifecycleArgs("failcache", lock: false))
    let first = failed.buttons["artwork-37"]
    XCTAssertTrue(first.waitForExistence(timeout: 16))
    let top = first.frame.minY
    try await Task.sleep(for: .milliseconds(6300))
    XCTAssertEqual(first.frame.minY, top, accuracy: 1)
    XCTAssertFalse(failed.descendants(matching: .any)["home.refresh.active"].exists)
    capture("29i-failed-keeps-cached-grid", failed)
    failed.terminate()
  }

  @MainActor
  func testDecodedArtworkTracksBothViewportEdges() async throws {
    try requireReading()
    let app = launch(homeLifecycleArgs("edges", lock: false))
    let first = app.buttons["artwork-1"]
    XCTAssertTrue(first.waitForExistence(timeout: 20))
    try await Task.sleep(for: .milliseconds(1450))
    let baseline = first.frame
    capture("30a-origin", app)
    glide(app, 0.83, 0.20)
    try await Task.sleep(for: .milliseconds(2650))
    capture("30b-decoded-after-edge", app)
    for _ in 0..<2 {
      glide(app, 0.81, 0.21)
      try await Task.sleep(for: .milliseconds(540))
    }
    capture("30c-deep", app)
    for _ in 0..<3 {
      glide(app, 0.20, 0.79)
      try await Task.sleep(for: .milliseconds(440))
    }
    if !first.exists || !first.isHittable { glide(app, 0.26, 0.54) }
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    XCTAssertTrue(first.isHittable)
    XCTAssertEqual(first.frame.width, baseline.width, accuracy: 1)
    capture("30d-retraced", app)
    app.terminate()

    let quiet = launch(homeLifecycleArgs("quietedges", lock: false) + ["--gallery-motion-reduced"])
    XCTAssertTrue(quiet.buttons["artwork-1"].waitForExistence(timeout: 20))
    try await Task.sleep(for: .milliseconds(1250))
    glide(quiet, 0.82, 0.24)
    glide(quiet, 0.25, 0.82)
    try await Task.sleep(for: .milliseconds(1050))
    XCTAssertTrue(quiet.buttons["artwork-1"].isHittable)
    quiet.buttons["artwork-1"].tap()
    XCTAssertTrue(quiet.navigationBars["作品"].waitForExistence(timeout: 12))
    capture("30e-quiet-detail", quiet)
    quiet.terminate()
  }

  // Invoked only by the dedicated simulator workflow. No external Pixiv
  // account, export or network connection is required.
  @MainActor
  func testArtworkBitmapMotion() async throws {
    guard ProcessInfo.processInfo.environment["EXPECT_GALLERY_MOTION"] == "1" else {
      throw XCTSkip("The explicit simulator motion run records the fixture video.")
    }
    let arguments = ["-galleryLayout.v1", "masonry", "-galleryColumns.v1", "2",
                     "-discoverPureBrowsing.v1", "NO"]
    let app = launch(arguments + ["--gallery-motion"])
    func card(_ id: Int) -> XCUIElement { app.buttons["artwork-\(id)"] }
    func drag(_ start: CGFloat, _ end: CGFloat) {
      let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: start))
      let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: end))
      from.press(forDuration: 0.06, thenDragTo: to, withVelocity: .slow,
                 thenHoldForDuration: 0.20)
    }
    XCTAssertTrue(card(1).waitForExistence(timeout: 18), app.debugDescription)
    let frame = card(1).frame
    try await Task.sleep(for: .seconds(2))
    XCTAssertEqual(card(1).frame.width, frame.width, accuracy: 1)
    XCTAssertEqual(card(1).frame.height, frame.height, accuracy: 1)
    capture("20a-delayed-cold", app)

    drag(0.23, 0.83)
    XCTAssertTrue(card(13).waitForExistence(timeout: 14), app.debugDescription)
    XCTAssertTrue(card(14).waitForExistence(timeout: 6))
    XCTAssertFalse(card(1).exists)
    try await Task.sleep(for: .seconds(2))
    capture("20b-changed-refresh", app)
    // Same first page: an instrumentation check below the UI layer rejects
    // duplicate bitmap entries, including ones too short for screenshots.
    drag(0.23, 0.83)
    try await Task.sleep(for: .milliseconds(1200))
    XCTAssertTrue(card(13).isHittable)
    capture("20c-identical-refresh", app)

    app.tabBars.buttons["搜索"].tap()
    XCTAssertTrue(app.textFields["search.query"].waitForExistence(timeout: 8))
    app.tabBars.buttons["首页"].tap()
    XCTAssertTrue(card(13).waitForExistence(timeout: 10))
    XCTAssertTrue(card(13).isHittable)

    for _ in 0..<6 {
      if card(15).exists && card(15).isHittable { break }
      drag(0.80, 0.26)
    }
    XCTAssertTrue(card(15).waitForExistence(timeout: 12), app.debugDescription)
    try await Task.sleep(for: .seconds(2))
    capture("20d-append", app)
    for _ in 0..<6 {
      if card(13).exists && card(13).isHittable { break }
      drag(0.26, 0.80)
    }
    XCTAssertTrue(card(13).isHittable)
    capture("20e-warm-return", app)
    app.terminate()

    let reduced = launch(arguments + ["--gallery-motion-reduced"])
    XCTAssertTrue(reduced.buttons["artwork-1"].waitForExistence(timeout: 18))
    try await Task.sleep(for: .seconds(2))
    capture("20f-reduced-motion", reduced)
  }

  // Checks native tab hits, including its real iOS 26 minimized position.
  // Network counting and the timing of the second pair are checked separately
  // against the transport's log, rather than a simulated view-model call.
  @MainActor
  func testHomeDoubleTapReturnsThenRefreshes() async throws {
    guard ProcessInfo.processInfo.environment["EXPECT_HOME_PAIRS"] == "1" else {
      throw XCTSkip("The native Home-tab run collects a local HTTP trace and a movie.")
    }
    let app = launch(homeLifecycleArgs("tab", lock: false))
    let screen = app.frame
    let home = app.tabBars.buttons["首页"]
    let source = app.buttons["discover.section"]
    let status = app.descendants(matching: .any)["home.refresh.active"]
    func card(_ id: Int) -> XCUIElement { app.buttons["artwork-\(id)"] }
    func drag(_ a: CGFloat, _ b: CGFloat) {
      let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: a))
      let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.50, dy: b))
      from.press(forDuration: 0.07, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.23)
    }
    func descend() {
      drag(0.78, 0.19)
      drag(0.78, 0.19)
      drag(0.78, 0.19)
      XCTAssertFalse(source.exists && source.isHittable)
      XCTAssertFalse(app.buttons["回到顶部"].exists)
      XCTAssertFalse(status.exists)
    }

    XCTAssertTrue(card(1).waitForExistence(timeout: 22))
    XCTAssertFalse(app.buttons["discover.pureBrowsing"].exists)
    XCTAssertFalse(app.buttons["纯看图"].exists)
    XCTAssertTrue(app.buttons["gallery.options"].exists)
    XCTAssertTrue(app.buttons["discover.explore"].exists)
    let y = card(1).frame.minY
    app.tabBars.buttons["搜索"].tap()
    XCTAssertTrue(app.textFields["search.query"].waitForExistence(timeout: 10))
    home.tap()
    XCTAssertTrue(card(1).waitForExistence(timeout: 10))
    XCTAssertFalse(status.exists)
    drag(0.67, 0.35)
    drag(0.33, 0.68)
    try await Task.sleep(for: .milliseconds(600))
    XCTAssertEqual(card(1).frame.minY, y, accuracy: 2)
    XCTAssertFalse(status.exists)
    capture("28a-manual-top-no-request", app)

    descend()
    capture("28b-minimized-no-arrow", app)
    // The first physical pair must be a return only, even from the collapsed
    // button. Use the recorded bar's position if XCTest omits the compact AX item.
    let compact = app.coordinate(withNormalizedOffset: CGVector(
      dx: 52 / screen.width, dy: 1 - 52 / screen.height))
    if home.exists && home.isHittable { home.doubleTap() } else { compact.doubleTap() }
    XCTAssertTrue(source.waitForExistence(timeout: 10), app.debugDescription)
    try await Task.sleep(for: .milliseconds(700))
    XCTAssertTrue(card(1).isHittable)
    XCTAssertEqual(card(1).frame.minY, y, accuracy: 2)
    XCTAssertFalse(status.exists)
    XCTAssertFalse(app.buttons["discover.pureBrowsing"].exists)
    XCTAssertTrue(app.buttons["gallery.options"].isHittable)
    capture("28c-returned-without-reloading", app)

    if home.exists && home.isHittable { home.doubleTap() } else { compact.doubleTap() }
    XCTAssertTrue(status.waitForExistence(timeout: 10), app.debugDescription)
    XCTAssertEqual(status.frame.midX, screen.midX, accuracy: 1.0)
    if home.exists && home.isHittable { home.doubleTap() } else { compact.doubleTap() }
    capture("28d-real-request-in-progress", app)
    XCTAssertTrue(card(25).waitForExistence(timeout: 18))
    XCTAssertFalse(status.exists)
    XCTAssertFalse(card(1).exists)
    try await Task.sleep(for: .milliseconds(1550))
    XCTAssertFalse(app.descendants(matching: .any)["home.refresh.result"].exists)
    capture("28e-after-top-refresh", app)

    descend()
    capture("28f-before-two-distinct-pairs", app)
    // A single synthesized four-touch sequence avoids XCTest's idle wait
    // between the two disjoint pairs; the app sees four real touch events.
    if home.exists && home.isHittable {
      home.tap(withNumberOfTaps: 4, numberOfTouches: 1)
    } else {
      compact.doubleTap()
      compact.doubleTap()
    }
    XCTAssertTrue(status.waitForExistence(timeout: 10), app.debugDescription)
    XCTAssertEqual(status.label, "正在刷新")
    XCTAssertEqual(status.frame.midX, screen.midX, accuracy: 1.0)
    capture("28g-refresh-while-returning", app)
    XCTAssertTrue(card(27).waitForExistence(timeout: 18))
    XCTAssertFalse(status.exists)
    XCTAssertEqual(card(27).frame.minY, y, accuracy: 2)
    try await Task.sleep(for: .milliseconds(1600))
    capture("28h-moving-pair-complete", app)
    if home.exists && home.isHittable { home.doubleTap() } else { compact.doubleTap() }
    XCTAssertTrue(app.staticTexts["刷新失败"].firstMatch.waitForExistence(timeout: 14))
    XCTAssertFalse(status.exists)
    XCTAssertTrue(card(27).exists)
    capture("28i-failure-keeps-art", app)
    pullHomeRefresh(app)
    XCTAssertTrue(card(31).waitForExistence(timeout: 16), app.debugDescription)
    XCTAssertFalse(status.exists)
    XCTAssertFalse(app.staticTexts["刷新失败"].exists)
    try await Task.sleep(for: .milliseconds(1500))
    capture("28j-pull-refresh", app)
    app.terminate()
  }

  @MainActor
  func testHomeRefreshWithLateAndBrokenImages() async throws {
    guard ProcessInfo.processInfo.environment["EXPECT_HOME_PAIRS"] == "1" else {
      throw XCTSkip("Requires the deterministic Home-tab transport.")
    }
    let app = launch(homeLifecycleArgs("latetab", lock: false))
    XCTAssertTrue(app.buttons["artwork-1"].waitForExistence(timeout: 18))
    try await Task.sleep(for: .milliseconds(1800))
    app.tabBars.buttons["首页"].doubleTap()
    XCTAssertTrue(app.buttons["artwork-25"].waitForExistence(timeout: 16), app.debugDescription)
    XCTAssertTrue(app.buttons["artwork-27"].waitForExistence(timeout: 6))
    XCTAssertTrue(app.buttons["artwork-26"].waitForExistence(timeout: 12))
    XCTAssertFalse(app.buttons["artwork-1"].exists)
    XCTAssertFalse(app.descendants(matching: .any)["home.refresh.active"].exists)
    capture("28n-independent-covers", app)
    // The next real HTTP response repeats the exact ordered IDs. The
    // successfully installed covers must not disappear and re-enter.
    app.tabBars.buttons["首页"].doubleTap()
    try await Task.sleep(for: .milliseconds(1950))
    XCTAssertTrue(app.buttons["artwork-25"].exists)
    XCTAssertTrue(app.buttons["artwork-26"].exists)
    capture("28o-unchanged-covers", app)
    app.terminate()
  }

  @MainActor
  func testHomeTabReducedMotionKeepsAStaticSnail() async throws {
    guard ProcessInfo.processInfo.environment["EXPECT_HOME_PAIRS"] == "1" else {
      throw XCTSkip("Requires the deterministic Home-tab transport.")
    }
    let app = launch(homeLifecycleArgs("quiettab", lock: false) + ["--gallery-motion-reduced"])
    let home = app.tabBars.buttons["首页"]
    let status = app.descendants(matching: .any)["home.refresh.active"]
    XCTAssertTrue(app.buttons["artwork-1"].waitForExistence(timeout: 20))
    try await Task.sleep(for: .milliseconds(1650))
    home.doubleTap()
    XCTAssertTrue(status.waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertEqual(status.label, "正在刷新")
    XCTAssertEqual(status.frame.midX, app.frame.midX, accuracy: 1.0)
    capture("28k-reduced-motion-static-snail", app)
    try await Task.sleep(for: .milliseconds(500))
    XCTAssertTrue(status.exists)
    capture("28l-reduced-motion-same-snail", app)
    XCTAssertTrue(app.buttons["artwork-25"].waitForExistence(timeout: 16))
    XCTAssertFalse(status.exists)
    try await Task.sleep(for: .milliseconds(1400))
    XCTAssertFalse(app.descendants(matching: .any)["home.refresh.result"].exists)
    capture("28m-reduced-finished", app)
  }

  @MainActor
  func testHomeRefreshDoesNotRepeatOnUnlock() async throws {
    try requireHomeLifecycle()
    let off = launch(homeLifecycleArgs("off", lock: false))
    XCTAssertTrue(off.buttons["artwork-1"].waitForExistence(timeout: 14))
    try await returnFromBackground(off)
    XCTAssertFalse(off.buttons["appLock.unlock"].exists)
    XCTAssertTrue(off.buttons["artwork-1"].waitForExistence(timeout: 7))
    try await Task.sleep(for: .milliseconds(900))
    XCTAssertFalse(off.buttons["artwork-13"].exists)
    pullHomeRefresh(off)
    XCTAssertTrue(off.buttons["artwork-13"].waitForExistence(timeout: 12))
    off.terminate()

    let locked = launch(homeLifecycleArgs("lock", lock: true))
    let unlock = locked.buttons["appLock.unlock"]
    XCTAssertTrue(unlock.waitForExistence(timeout: 7))
    XCTAssertFalse(locked.buttons["artwork-1"].exists)
    XCTAssertFalse(locked.buttons["artwork-37"].exists)
    XCTAssertFalse(locked.tabBars.buttons["首页"].exists)
    capture("27a-cold-lock", locked)
    unlock.tap()
    try await Task.sleep(for: .milliseconds(600))
    XCTAssertTrue(unlock.exists && unlock.isEnabled)
    XCTAssertFalse(locked.buttons["artwork-37"].exists)
    unlock.tap()
    XCTAssertTrue(locked.buttons["artwork-37"].waitForExistence(timeout: 9))
    XCTAssertTrue(locked.buttons["artwork-1"].waitForExistence(timeout: 14))
    XCTAssertFalse(locked.buttons["artwork-37"].exists)
    capture("27b-first-unlock", locked)
    try await returnFromBackground(locked)
    XCTAssertTrue(unlock.waitForExistence(timeout: 8))
    XCTAssertFalse(locked.buttons["artwork-1"].exists)
    XCTAssertFalse(locked.tabBars.buttons["首页"].exists)
    unlock.tap()
    XCTAssertTrue(locked.buttons["artwork-1"].waitForExistence(timeout: 12))
    try await Task.sleep(for: .milliseconds(950))
    XCTAssertFalse(locked.buttons["artwork-13"].exists)
    capture("27c-unlock-keeps-first-page", locked)
    pullHomeRefresh(locked)
    XCTAssertTrue(locked.buttons["artwork-13"].waitForExistence(timeout: 12))
    locked.terminate()

    let inflight = launch(homeLifecycleArgs("inflight", lock: true))
    defer { inflight.terminate() }
    let again = inflight.buttons["appLock.unlock"]
    XCTAssertTrue(again.waitForExistence(timeout: 7))
    again.tap()
    XCTAssertTrue(inflight.tabBars.buttons["首页"].waitForExistence(timeout: 9))
    XCTAssertFalse(inflight.buttons["artwork-1"].exists)
    try await returnFromBackground(inflight)
    XCTAssertTrue(again.waitForExistence(timeout: 8))
    XCTAssertFalse(inflight.buttons["artwork-1"].exists)
    again.tap()
    XCTAssertTrue(inflight.buttons["artwork-1"].waitForExistence(timeout: 18))
    XCTAssertFalse(inflight.buttons["artwork-13"].exists)
    capture("27d-inflight-survives-lock", inflight)
  }

  @MainActor
  func testHomeRefreshKeepsAccountScope() async throws {
    try requireHomeLifecycle()
    let app = launch(homeLifecycleArgs("account", lock: true))
    let unlock = app.buttons["appLock.unlock"]
    XCTAssertTrue(unlock.waitForExistence(timeout: 7))
    unlock.tap()
    XCTAssertTrue(app.buttons["artwork-1"].waitForExistence(timeout: 14))
    try await returnFromBackground(app)
    XCTAssertTrue(unlock.waitForExistence(timeout: 8))
    XCTAssertFalse(app.buttons["artwork-1"].exists)
    unlock.tap()
    XCTAssertTrue(app.buttons["artwork-1"].waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["artwork-13"].exists)
    app.tabBars.buttons["我的"].tap()
    let account = app.buttons["library.account"]
    XCTAssertTrue(account.waitForExistence(timeout: 9))
    account.tap()
    let guest = app.buttons["accounts.guest"]
    XCTAssertTrue(guest.waitForExistence(timeout: 8))
    guest.tap()
    try await Task.sleep(for: .milliseconds(350))
    app.tabBars.buttons["首页"].tap()
    XCTAssertTrue(app.buttons["artwork-15"].waitForExistence(timeout: 14))
    XCTAssertFalse(app.buttons["artwork-1"].exists)
    capture("27e-new-account-scope", app)
    app.terminate()
  }

  private func requireHomeLifecycle() throws {
    guard ProcessInfo.processInfo.environment["EXPECT_HOME_LIFECYCLE"] == "1" else {
      throw XCTSkip("The dedicated local Home lifecycle run captures per-account HTTP counts.")
    }
  }

  private func homeLifecycleArgs(_ scenario: String, lock: Bool) -> [String] {
    ["--gallery-lifecycle-\(scenario)", "-appLock.v1", lock ? "YES" : "NO",
     "-discoverPureBrowsing.v1", "NO", "-galleryLayout.v1", "masonry", "-galleryColumns.v1", "2"]
  }

  @MainActor
  private func returnFromBackground(_ app: XCUIApplication) async throws {
    XCUIDevice.shared.press(.home)
    try await Task.sleep(for: .milliseconds(850))
    app.activate()
  }

  @MainActor
  private func pullHomeRefresh(_ app: XCUIApplication) {
    let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.22))
    let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.85))
    from.press(forDuration: 0.06, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.22)
  }

  @MainActor
  func testBookmarkInsertsRegularWorksThatSurviveOtherActions() async throws {
    let app = launch(["--gallery-bookmark", "-discover.relatedAfterHeart.v1", "YES",
                      "-galleryColumns.v1", "2", "-galleryLayout.v1", "masonry"])
    func card(_ id: Int) -> XCUIElement { app.buttons["artwork-\(id)"] }
    func heart(_ id: Int) -> XCUIElement { app.buttons["artwork.quickBookmark.\(id)"] }
    let exit = app.buttons["discover.exitPureBrowsing"]
    if exit.exists { exit.tap() }
    XCTAssertTrue(heart(1).waitForExistence(timeout: 20))
    try await Task.sleep(for: .milliseconds(1050))
    let first = card(1).frame
    let control = heart(1).frame
    XCTAssertFalse(heart(1).isSelected)
    XCTAssertFalse(card(25).exists)
    capture("20g0-before-heart", app)
    heart(1).press(forDuration: 0.14)
    XCTAssertTrue(card(25).waitForExistence(timeout: 16), app.debugDescription)
    try await Task.sleep(for: .milliseconds(1250))
    XCTAssertTrue(heart(1).isSelected)
    XCTAssertTrue(card(25).isHittable && heart(25).isHittable)
    XCTAssertTrue(card(26).isHittable && heart(26).isHittable)
    XCTAssertEqual(card(1).frame.minY, first.minY, accuracy: 1)
    XCTAssertEqual(card(25).frame.minY, first.minY, accuracy: 1)
    XCTAssertEqual(card(25).frame.width, first.width, accuracy: 1)
    XCTAssertEqual(card(26).frame.width, first.width, accuracy: 1)
    XCTAssertFalse(app.buttons["discover.hideSimilar"].exists)
    XCTAssertFalse(app.staticTexts["相似作品"].exists)
    XCTAssertFalse(app.navigationBars["作品"].exists)
    capture("20g-five-real-works", app)

    // The first inserted work is itself a normal card. Bookmark it to grow
    // the same feed again, while retaining every item from the first response.
    let second = card(25).frame
    heart(25).press(forDuration: 0.14)
    XCTAssertTrue(card(31).waitForExistence(timeout: 15), app.debugDescription)
    try await Task.sleep(for: .milliseconds(1100))
    XCTAssertTrue(heart(1).isSelected && heart(25).isSelected)
    XCTAssertTrue(card(25).isHittable && card(31).isHittable)
    XCTAssertTrue(heart(25).isHittable && heart(31).isHittable)
    XCTAssertEqual(card(1).frame.minY, first.minY, accuracy: 1)
    XCTAssertEqual(card(25).frame.minY, second.minY, accuracy: 1)
    capture("20g2-both-batches", app)
    let before = card(25).frame
    app.tabBars.buttons["搜索"].tap()
    XCTAssertTrue(app.textFields["search.query"].waitForExistence(timeout: 10))
    app.tabBars.buttons["首页"].tap()
    XCTAssertTrue(card(25).waitForExistence(timeout: 10))
    XCTAssertTrue(card(31).isHittable)
    card(25).tap()
    let detail = app.navigationBars["作品"]
    XCTAssertTrue(detail.waitForExistence(timeout: 12))
    detail.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(heart(25).waitForExistence(timeout: 12))
    XCTAssertTrue(card(31).isHittable)
    XCTAssertEqual(card(25).frame.minY, before.minY, accuracy: 1)
    capture("20g3-detail-return", app)

    XCTAssertFalse(app.buttons["discover.pureBrowsing"].exists)
    XCTAssertFalse(exit.exists)
    XCTAssertTrue(heart(1).waitForExistence(timeout: 10))
    try await Task.sleep(for: .milliseconds(600))
    XCTAssertTrue(heart(1).isSelected && heart(25).isSelected)
    XCTAssertTrue(card(25).isHittable && card(31).isHittable)
    XCTAssertEqual(card(1).frame.minX, first.minX, accuracy: 1)
    XCTAssertEqual(card(1).frame.width, first.width, accuracy: 1)
    XCTAssertEqual(heart(1).frame.maxX, control.maxX, accuracy: 1)
    XCTAssertEqual(heart(1).frame.maxY, control.maxY, accuracy: 1)
    capture("20h-retained-hearts", app)
    heart(1).press(forDuration: 0.14)
    let sourceHeart = heart(1)
    let removed = XCTNSPredicateExpectation(
      predicate: NSPredicate(format: "label == %@", "收藏到 Pixiv"), object: sourceHeart)
    XCTAssertEqual(XCTWaiter.wait(for: [removed], timeout: 8), .completed, app.debugDescription)
    try await Task.sleep(for: .seconds(1))
    XCTAssertNotEqual(sourceHeart.value as? String, "待同步")
    XCTAssertNotEqual(sourceHeart.value as? String, "同步失败")
    XCTAssertFalse(sourceHeart.isSelected)
    XCTAssertTrue(heart(25).isSelected)
    XCTAssertTrue(card(25).isHittable && card(31).isHittable)
    XCTAssertEqual(card(25).frame.minY, before.minY, accuracy: 1)
    capture("20h2-still-here-after-unheart", app)
  }

  @MainActor
  func testConfirmedHeartSurvivesAStalledSecondThumbnail() async throws {
    let app = launch(["--gallery-bookmark", "--delayed-related", "-discover.relatedAfterHeart.v1", "YES",
                      "-galleryColumns.v1", "2", "-galleryLayout.v1", "masonry"])
    let exit = app.buttons["discover.exitPureBrowsing"]
    if exit.exists { exit.tap() }
    XCTAssertTrue(app.buttons["artwork-1"].waitForExistence(timeout: 18))
    try await Task.sleep(for: .milliseconds(950))
    let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.73))
    origin.press(forDuration: 0.08, thenDragTo: origin.withOffset(CGVector(dx: 0, dy: -315)),
                 withVelocity: .slow, thenHoldForDuration: 0.30)
    try await Task.sleep(for: .milliseconds(550))
    let heart = app.buttons["artwork.quickBookmark.6"]
    let source = app.buttons["artwork-6"]
    XCTAssertTrue(heart.waitForExistence(timeout: 12))
    let frame = source.frame
    XCTAssertGreaterThan(frame.minX, app.frame.width / 2)
    XCTAssertTrue(heart.isHittable && heart.isEnabled && !heart.isSelected)
    capture("20i0-scrolled-right-source", app)
    heart.press(forDuration: 0.14)
    let ready = app.buttons["artwork-25"]
    XCTAssertTrue(ready.waitForExistence(timeout: 15), app.debugDescription)
    try await Task.sleep(for: .milliseconds(1650))
    XCTAssertTrue(heart.isSelected)
    XCTAssertTrue(ready.isHittable)
    XCTAssertEqual(ready.frame.width, frame.width, accuracy: 2)
    XCTAssertFalse(app.navigationBars["作品"].exists)
    XCTAssertEqual(source.frame.minY, frame.minY, accuracy: 1)
    capture("20i-ready-before-slow-cover", app)
    try await Task.sleep(for: .seconds(9))
    XCTAssertTrue(ready.isHittable && heart.isSelected)
    XCTAssertTrue(app.buttons["artwork-26"].exists)
    XCTAssertEqual(source.frame.minY, frame.minY, accuracy: 1)
    capture("20i2-slow-neighbor-resolved", app)
  }

  @MainActor
  func testRelatedSurfaceIsClearAndInertUntilContentsArrive() async throws {
    guard ProcessInfo.processInfo.environment["EXPECT_RELATED_SURFACE"] == "1" else {
      throw XCTSkip("The delayed dark surface test runs with the recording job.")
    }
    let app = launch(["--gallery-bookmark", "--gallery-surface", "-appAppearance.v1", "深色",
                      "-AppleInterfaceStyle", "Dark", "-discover.relatedAfterHeart.v1", "YES",
                      "-galleryColumns.v1", "2", "-galleryLayout.v1", "masonry"])
    let exit = app.buttons["discover.exitPureBrowsing"]
    if exit.exists { exit.tap() }
    func card(_ id: Int) -> XCUIElement { app.buttons["artwork-\(id)"] }
    func heart(_ id: Int) -> XCUIElement { app.buttons["artwork.quickBookmark.\(id)"] }
    XCTAssertTrue(heart(1).waitForExistence(timeout: 18))
    try await Task.sleep(for: .milliseconds(1200))
    let first = card(1).frame
    capture("20l0-dark-source", app)
    heart(1).press(forDuration: 0.14)
    XCTAssertTrue(heart(25).waitForExistence(timeout: 16))
    try await Task.sleep(for: .milliseconds(550))
    XCTAssertTrue(heart(1).isSelected && card(25).isHittable && heart(25).isHittable)
    XCTAssertEqual(card(1).frame.minY, first.minY, accuracy: 1)
    for id in [26, 27] {
      XCTAssertFalse(card(id).exists, app.debugDescription)
      XCTAssertFalse(heart(id).exists, app.debugDescription)
    }

    // While a JPEG is still unavailable the full cover and caption rectangle
    // must be indistinguishable from the gutter, not merely dimmed.
    let shot = app.screenshot()
    let proof = XCTAttachment(screenshot: shot)
    proof.name = "20l1-dark-transparent-reservations"
    proof.lifetime = .keepAlways
    add(proof)
    let screen = app.frame
    let region = CGRect(x: first.minX + 3, y: first.maxY + 12,
                        width: first.width - 6, height: first.width * 0.87 + 22)
    let art = try XCTUnwrap(shot.image.cgImage)
    let factor = CGFloat(art.width) / screen.width
    let band = CGRect(x: 0, y: region.minY * factor,
                      width: CGFloat(art.width), height: region.height * factor).integral
    let crop = try XCTUnwrap(art.cropping(to: band))
    let w = Int(screen.width), h = Int(region.height)
    let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    var rgba = [UInt8](repeating: 0, count: w * h * 4)
    try rgba.withUnsafeMutableBytes { data in
      let canvas = try XCTUnwrap(CGContext(data: data.baseAddress, width: w, height: h,
        bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format))
      canvas.draw(crop, in: CGRect(x: 0, y: 0, width: CGFloat(w), height: CGFloat(h)))
    }
    XCTAssertLessThan(Int(rgba[4 * 8]), 90)
    var changed = 0
    for y in 1..<(h - 1) {
      let background = 4 * (y * w + 8)
      for x in Int(region.minX)..<Int(region.maxX) {
        let point = 4 * (y * w + x)
        if (0...2).contains(where: { abs(Int(rgba[point + $0]) - Int(rgba[background + $0])) > 5 }) {
          changed += 1
        }
      }
    }
    XCTAssertLessThan(changed, 6, "Unloaded cover, title or control was already painted.")
    let target = app.coordinate(withNormalizedOffset: CGVector(
      dx: (first.maxX - 18) / screen.width,
      dy: (first.maxY + 8 + first.width * 520 / 600 - 18) / screen.height))
    target.tap()
    XCTAssertFalse(app.navigationBars["作品"].exists)
    XCTAssertTrue(heart(1).isSelected)
    heart(1).press(forDuration: 0.14)
    XCTAssertTrue(heart(26).waitForExistence(timeout: 15))
    XCTAssertTrue(heart(27).waitForExistence(timeout: 10))
    XCTAssertTrue(card(26).isHittable && card(27).isHittable)
    XCTAssertFalse(heart(1).isSelected || heart(26).isSelected)
    XCTAssertEqual(card(1).frame.minY, first.minY, accuracy: 1)
    capture("20l2-dark-late-and-failed", app)
  }

  @MainActor
  func testRelatedCardsStayStillWithReducedMotion() async throws {
    let app = launch(["--gallery-bookmark", "--gallery-motion-reduced", "-discover.relatedAfterHeart.v1", "YES",
                      "-galleryColumns.v1", "2", "-galleryLayout.v1", "masonry"])
    let exit = app.buttons["discover.exitPureBrowsing"]
    if exit.exists { exit.tap() }
    let heart = app.buttons["artwork.quickBookmark.1"]
    XCTAssertTrue(heart.waitForExistence(timeout: 16))
    try await Task.sleep(for: .milliseconds(950))
    let frame = app.buttons["artwork-1"].frame
    heart.press(forDuration: 0.14)
    XCTAssertTrue(app.buttons["artwork-25"].waitForExistence(timeout: 14))
    try await Task.sleep(for: .milliseconds(1100))
    XCTAssertTrue(heart.isSelected && app.buttons["artwork-26"].isHittable)
    XCTAssertEqual(app.buttons["artwork-1"].frame.minY, frame.minY, accuracy: 1)
    capture("20k-static-insertion", app)
  }

  @MainActor
  func testRelatedWorksSurvivePaginationAndFailedRefresh() async throws {
    let app = launch(["--gallery-bookmark", "--related-history", "-discover.relatedAfterHeart.v1", "YES",
                      "-galleryColumns.v1", "2", "-galleryLayout.v1", "masonry"])
    let exit = app.buttons["discover.exitPureBrowsing"]
    if exit.exists { exit.tap() }
    func card(_ id: Int) -> XCUIElement { app.buttons["artwork-\(id)"] }
    func drag(_ a: CGFloat, _ b: CGFloat) {
      let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: a))
      let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: b))
      from.press(forDuration: 0.08, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 0.24)
    }
    let heart = app.buttons["artwork.quickBookmark.1"]
    XCTAssertTrue(heart.waitForExistence(timeout: 20))
    try await Task.sleep(for: .seconds(1))
    heart.press(forDuration: 0.14)
    XCTAssertTrue(card(25).waitForExistence(timeout: 15))
    for _ in 0..<8 {
      if card(20).exists && card(20).isHittable { break }
      drag(0.78, 0.25)
    }
    XCTAssertTrue(card(20).waitForExistence(timeout: 15))
    capture("20j-more", app)
    XCTAssertFalse(app.buttons["回到顶部"].exists)
    let home = app.tabBars.buttons["首页"]
    if home.exists && home.isHittable {
      home.doubleTap()
    } else {
      app.coordinate(withNormalizedOffset: CGVector(
        dx: 52 / app.frame.width, dy: 1 - 52 / app.frame.height)).doubleTap()
    }
    try await Task.sleep(for: .milliseconds(1550))
    XCTAssertTrue(heart.waitForExistence(timeout: 12))
    XCTAssertTrue(card(25).isHittable)
    // A controlled server error on the first pull must preserve everything.
    drag(0.24, 0.82)
    let failed = app.staticTexts["刷新失败"]
    XCTAssertTrue(failed.waitForExistence(timeout: 16), app.debugDescription)
    XCTAssertTrue(card(25).exists)
    XCTAssertTrue(heart.isSelected)
    capture("20j1-failed-refresh-keeps-insert", app)
    drag(0.24, 0.82)
    XCTAssertTrue(card(13).waitForExistence(timeout: 16))
    XCTAssertFalse(failed.exists)
    XCTAssertFalse(card(25).exists)
    XCTAssertFalse(card(1).exists)
    capture("20j2-fresh-replacement", app)
  }

  @MainActor
  func testDiscoverControlsScrollAwayAndReturn() async throws {
    let app = launch(["--gallery-motion", "-galleryLayout.v1", "masonry", "-galleryColumns.v1", "2"])
    let exit = app.buttons["discover.exitPureBrowsing"]
    if exit.exists { exit.tap() }
    let category = app.buttons["discover.section"]
    let controls = [category, app.buttons["discover.explore"], app.buttons["gallery.options"]]
    XCTAssertFalse(app.buttons["discover.pureBrowsing"].exists)
    let first = app.buttons["artwork-1"]
    XCTAssertTrue(first.waitForExistence(timeout: 24), app.debugDescription)
    XCTAssertTrue(controls.allSatisfy { $0.isHittable })
    XCTAssertFalse(app.navigationBars["推荐"].isHittable)
    let top = category.frame
    let width = app.frame.width
    XCTAssertGreaterThan(top.minY, 20)
    XCTAssertGreaterThanOrEqual(top.height, 44)
    XCTAssertGreaterThanOrEqual(first.frame.minY, top.maxY)
    // Wait for real, non-neutral postcard pixels rather than the existence
    // of a placeholder or a navigation link in the accessibility tree.
    let sample = first.frame.minY + first.frame.width * 0.9
    for _ in 0..<12 {
      if postcardBand(in: app.screenshot(), y: sample, screenWidth: width) { break }
      try await Task.sleep(for: .milliseconds(500))
    }
    let baseline = app.screenshot()
    XCTAssertTrue(postcardBand(in: baseline, y: sample, screenWidth: width))
    let firstY = first.frame.minY
    XCTAssertGreaterThan(controlTint(in: baseline, through: firstY - 4, screenWidth: width), 4)
    capture("21a-top-controls", app)

    func drag(_ points: CGFloat) {
      // Use the 8 pt gutter between the two fixed fixture columns. The
      // purpose here is the header, not the card's tap / hold recognizer.
      let origin = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.48))
      let end = origin.withOffset(CGVector(dx: 0, dy: points))
      origin.press(forDuration: 0.08, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.30)
    }

    // Stop where the old icons would overlap the clock and battery. A
    // hidden tap target is also a failure, not just a visible pink glyph.
    let statusMidY = max(8, (top.minY - 12) / 2)
    drag(statusMidY - top.midY - 10)
    try await Task.sleep(for: .milliseconds(550))
    let pausedY = first.frame.minY
    let travel = firstY - pausedY
    let paused = app.screenshot()
    let partial = XCTAttachment(screenshot: paused)
    partial.name = "21d-status-bar-stop"
    partial.lifetime = .keepAlways
    add(partial)
    XCTAssertEqual(top.midY - travel, statusMidY, accuracy: 16)
    // Allow the accessibility snapshot to catch up with the layout pass;
    // the screenshot above still samples the original stop, not a retry.
    for _ in 0..<4 {
      if controls.allSatisfy({ !$0.exists || !$0.isHittable }) { break }
      try await Task.sleep(for: .milliseconds(120))
    }
    XCTAssertTrue(controls.allSatisfy { !$0.exists || !$0.isHittable }, app.debugDescription)
    XCTAssertEqual(controlTint(in: paused, through: pausedY - 4, screenWidth: width), 0)

    // Continue to the same 212 pt offset, accounting for touch slop on the
    // second drag. Artwork should now fill both the old strip and status area.
    drag(-222 + travel)
    try await Task.sleep(for: .milliseconds(650))
    let scrolled = app.screenshot()
    let proof = XCTAttachment(screenshot: scrolled)
    proof.name = "21b-full-bleed-scroll"
    proof.lifetime = .keepAlways
    add(proof)
    XCTAssertTrue(controls.allSatisfy { !$0.exists || !$0.isHittable })
    XCTAssertFalse(app.navigationBars["推荐"].isHittable)
    XCTAssertFalse(exit.exists)
    XCTAssertTrue(postcardBand(in: scrolled, y: 32, screenWidth: width))
    XCTAssertTrue(postcardBand(in: scrolled, y: top.midY, screenWidth: width))

    drag(262)
    try await Task.sleep(for: .milliseconds(750))
    XCTAssertTrue(category.waitForExistence(timeout: 8))
    XCTAssertTrue(controls.allSatisfy { $0.isHittable })
    XCTAssertEqual(category.frame.minY, top.minY, accuracy: 2)
    XCTAssertTrue(app.tabBars.buttons["首页"].isHittable)
    capture("21c-top-return", app)

    // Switching to a login-only category as a guest must never strand us.
    category.tap()
    let latest = app.buttons["最新插画"]
    XCTAssertTrue(latest.waitForExistence(timeout: 8))
    latest.tap()
    XCTAssertTrue(app.buttons["gallery.options"].waitForNonExistence(timeout: 8))
    XCTAssertFalse(app.buttons["discover.pureBrowsing"].exists)
    XCTAssertTrue(category.waitForExistence(timeout: 8))
    XCTAssertTrue(category.isHittable)
    XCTAssertEqual(category.label, "最新插画")
    category.tap()
    let recommendations = app.buttons["推荐"]
    XCTAssertTrue(recommendations.waitForExistence(timeout: 8))
    recommendations.tap()
    XCTAssertTrue(app.buttons["gallery.options"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.buttons["discover.pureBrowsing"].exists)
    XCTAssertTrue(controls.allSatisfy { $0.isHittable })
  }

  // The iPhone fixture has a neutral background and rose controls. Calibrate
  // on the visible controls first; a crop or decode error is not a zero count.
  @MainActor
  private func controlTint(in shot: XCUIScreenshot, through y: CGFloat, screenWidth: CGFloat) -> Int {
    guard let image = shot.image.cgImage, screenWidth > 0, y > 0 else { return -1 }
    let height = y * CGFloat(image.width) / screenWidth
    let region = CGRect(x: 0, y: 0, width: CGFloat(image.width), height: height)
    guard let crop = image.cropping(to: region) else { return -1 }
    let width = 201
    let rows = max(1, Int(y / 2))
    let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    var pixels = [UInt8](repeating: 0, count: width * rows * 4)
    let rendered = pixels.withUnsafeMutableBytes { data -> Bool in
      guard let canvas = CGContext(data: data.baseAddress, width: width, height: rows,
                                   bitsPerComponent: 8, bytesPerRow: width * 4,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format)
      else { return false }
      canvas.draw(crop, in: CGRect(x: 0, y: 0, width: CGFloat(width), height: CGFloat(rows)))
      return true
    }
    guard rendered else { return -1 }
    return stride(from: 0, to: pixels.count, by: 4).filter { i in
      let red = Int(pixels[i]), green = Int(pixels[i + 1]), blue = Int(pixels[i + 2])
      return red > 100 && red - green > 48 && blue - green > 14 && red > blue
    }.count
  }

  // Only sample the left image, away from the inter-column gap. A toolbar,
  // white strip or pink placeholder cannot pass as the blue/green fixture.
  @MainActor
  private func postcardBand(in shot: XCUIScreenshot, y: CGFloat, screenWidth: CGFloat) -> Bool {
    guard let image = shot.image.cgImage, screenWidth > 0 else { return false }
    let scale = CGFloat(image.width) / screenWidth
    let band = CGRect(x: CGFloat(image.width) * 0.09, y: (y - 4) * scale,
                      width: CGFloat(image.width) * 0.31, height: 8 * scale).integral
    guard let crop = image.cropping(to: band) else { return false }
    let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    var rgba = [UInt8](repeating: 0, count: 24 * 4)
    rgba.withUnsafeMutableBytes { data in
      guard let canvas = CGContext(data: data.baseAddress, width: 24, height: 1,
                                   bitsPerComponent: 8, bytesPerRow: 24 * 4,
                                   space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: format)
      else { return }
      canvas.draw(crop, in: CGRect(x: 0, y: 0, width: 24, height: 1))
    }
    let tealOrBlue = stride(from: 0, to: rgba.count, by: 4).filter { index in
      Int(max(rgba[index + 1], rgba[index + 2])) - Int(rgba[index]) > 22
    }
    return tealOrBlue.count >= 9
  }

  @MainActor
  func testDiscoverRankingsAndRememberedGalleryLayout() {
    let app = launch()
    let explore = app.buttons["discover.explore"]
    XCTAssertTrue(explore.waitForExistence(timeout: 20))
    XCTAssertTrue(explore.isHittable)
    XCTAssertFalse(app.buttons["discover.rankings"].exists)
    XCTAssertFalse(app.buttons["discover.trending"].exists)
    XCTAssertFalse(app.buttons["discover.following"].exists)
    XCTAssertFalse(app.buttons["discover.shaft"].exists)
    // Give the real guest feed time to appear in the release preview, including on a cold start.
    let firstWork = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "artwork-")).firstMatch
    _ = firstWork.waitForExistence(timeout: 10)
    capture("01-discover", app)
    explore.tap()
    let trending = app.buttons["discover.trending"]
    XCTAssertTrue(trending.waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["discover.rankings"].exists)
    XCTAssertTrue(app.buttons["discover.following"].exists)
    XCTAssertTrue(app.buttons["discover.shaft"].exists)
    capture("01b-explore-menu", app)
    trending.tap()
    XCTAssertTrue(app.navigationBars["热门与特辑"].waitForExistence(timeout: 8))
    app.navigationBars.buttons.element(boundBy: 0).tap()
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
    explore.tap()
    let ranking = app.buttons["discover.rankings"]
    XCTAssertTrue(ranking.waitForExistence(timeout: 5))
    ranking.tap()
    XCTAssertTrue(app.navigationBars["排行榜"].waitForExistence(timeout: 8))
    app.buttons["rankings.date"].tap()
    XCTAssertTrue(app.navigationBars["选择榜单日期"].waitForExistence(timeout: 5))
    app.buttons["rankings.dateDone"].tap()
    capture("03-rankings", app)
    app.terminate()
    app.launch()
    app.buttons["gallery.options"].tap()
    XCTAssertTrue(app.buttons["gallery.mode.justified"].isSelected)
    app.buttons["gallery.mode.masonry"].tap()
    app.buttons["gallery.done"].tap()
  }

  @MainActor
  func testHomeHasNoManualFullscreenButton() async throws {
    let app = launch(["--gallery-motion", "-galleryLayout.v1", "masonry", "-galleryColumns.v1", "2"])
    let exit = app.buttons["discover.exitPureBrowsing"]
    if exit.exists { exit.tap() } // Upgrade from a previously saved mode.
    let first = app.buttons["artwork-1"]
    XCTAssertTrue(first.waitForExistence(timeout: 18))
    XCTAssertFalse(app.buttons["discover.pureBrowsing"].exists)
    XCTAssertFalse(app.buttons["纯看图"].exists)
    XCTAssertFalse(exit.exists)
    XCTAssertTrue(app.tabBars.buttons["首页"].exists)
    XCTAssertTrue(app.buttons["discover.explore"].isHittable)
    let options = app.buttons["gallery.options"]
    XCTAssertTrue(options.isHittable)
    XCTAssertLessThan(app.frame.maxX - options.frame.maxX, 42)
    try await Task.sleep(for: .seconds(2))
    capture("17-discover-natural", app)
  }

  @MainActor
  func testGalleryCardHasIndependentBookmarkAndRelatedActions() throws {
    let app = launch()
    let mine = app.tabBars.buttons["我的"]
    XCTAssertTrue(mine.waitForExistence(timeout: 15))
    mine.tap()
    let saved = app.buttons["library.savedWorks"]
    XCTAssertTrue(saved.waitForExistence(timeout: 15))
    saved.tap()
    let artwork = app.buttons["artwork-\(offlineArtworkID)"]
    let heart = app.buttons["artwork.quickBookmark.\(offlineArtworkID)"]
    let relatedID = "artwork.related.\(offlineArtworkID)"
    XCTAssertTrue(artwork.waitForExistence(timeout: 15))
    XCTAssertTrue(heart.waitForExistence(timeout: 8))
    XCTAssertTrue(heart.isHittable)
    XCTAssertEqual(heart.label, "登录后收藏")
    XCTAssertEqual(heart.frame.width, 44, accuracy: 1)
    XCTAssertEqual(heart.frame.height, 44, accuracy: 1)
    XCTAssertEqual(heart.frame.maxX, artwork.frame.maxX, accuracy: 1)
    XCTAssertFalse(app.buttons[relatedID].exists, "The secondary action must not cover the artwork")
    XCTAssertFalse(app.buttons["找相似作品"].exists)
    capture("14a-quiet-heart", app)

    // The card itself remains a normal navigation link. A long press, not
    // a second persistent overlay or a bookmark, reveals the related feed.
    // Give the native iOS context-menu recognizer enough hold time even
    // on a saturated simulator. A detail push must still fail this test.
    XCTAssertTrue(artwork.isHittable)
    artwork.coordinate(withNormalizedOffset: CGVector(dx: 0.32, dy: 0.3)).press(forDuration: 2.0)
    let related = app.descendants(matching: .any)
      .matching(NSPredicate(format: "identifier == %@ OR label == %@", relatedID, "找相似作品"))
      .firstMatch
    XCTAssertTrue(related.waitForExistence(timeout: 8), app.debugDescription)
    XCTAssertTrue(related.isHittable)
    XCTAssertFalse(app.navigationBars["作品"].exists)
    capture("14b-related-menu", app)
    related.tap()
    XCTAssertTrue(app.navigationBars["找相似"].waitForExistence(timeout: 12))
    app.navigationBars["找相似"].buttons["关闭"].tap()
    XCTAssertTrue(heart.waitForExistence(timeout: 12))
    heart.tap()
    XCTAssertTrue(app.navigationBars["登录 Pixiv"].waitForExistence(timeout: 8))
  }

  @MainActor
  func testSearchLibraryAndDownloads() throws {
    let app = launch()
    app.tabBars.buttons["搜索"].tap()
    let field = app.textFields["search.query"]
    XCTAssertTrue(field.waitForExistence(timeout: 8))
    capture("04-search", app)
    let filters = app.buttons["search.filters"]
    XCTAssertTrue(filters.exists)
    XCTAssertTrue(filters.label.contains("搜索筛选"))
    XCTAssertTrue(app.buttons["search.quickSort"].exists)
    filters.tap()
    XCTAssertTrue(app.buttons["search.filters.apply"].waitForExistence(timeout: 5))
    XCTAssertTrue(app.buttons["search.filters.datePresets"].exists)
    app.buttons["search.filters.cancel"].tap()
    if app.buttons["search.entry.seascape"].exists {
      app.buttons["search.entry.seascape"].tap()
    } else {
      field.tap()
      field.typeText("seascape\n")
    }
    let resultFilters = app.buttons["search.filters"]
    XCTAssertTrue(resultFilters.waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["search.quickSort"].exists)
    XCTAssertEqual(app.staticTexts["search.committedQuery"].label, "seascape")
    XCTAssertTrue(app.buttons["search.pinQuery"].exists)
    app.buttons["search.editQuery"].tap()
    XCTAssertTrue(field.waitForExistence(timeout: 8))
    XCTAssertEqual(field.value as? String, "seascape")
    app.buttons["search.artists"].tap()
    XCTAssertTrue(app.navigationBars["搜索画师"].waitForExistence(timeout: 8))
    XCTAssertEqual(app.searchFields.firstMatch.value as? String, "seascape")
    app.tabBars.buttons["我的"].tap()
    XCTAssertTrue(app.buttons["library.downloads"].waitForExistence(timeout: 8))
    capture("05-library", app)
    app.buttons["library.settings"].tap()
    let appearances = ["system", "light", "dark"].map { app.buttons["settings.appearance.\($0)"] }
    let original = try XCTUnwrap(appearances.first(where: \.isSelected))
    let alternate = try XCTUnwrap(appearances.first { !$0.isSelected })
    alternate.tap()
    XCTAssertTrue(alternate.isSelected)
    original.tap()
    XCTAssertTrue(original.isSelected)
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.buttons["library.downloads"].tap()
    XCTAssertTrue(app.navigationBars["下载"].waitForExistence(timeout: 8))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.buttons["library.books"].tap()
    XCTAssertTrue(app.navigationBars["本地书库"].waitForExistence(timeout: 8))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    let chat = app.buttons["library.chat"]
    if !chat.isHittable { app.swipeUp() }
    chat.tap()
    XCTAssertTrue(app.navigationBars["Shaft 聊天"].waitForExistence(timeout: 8))
    app.buttons["连接聊天服务"].tap()
    XCTAssertTrue(app.navigationBars["聊天服务"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.buttons["连接"].isEnabled)
    app.buttons["取消"].tap()
  }

  @MainActor
  func testLibraryWithLargeTextInDarkAppearance() {
    let app = launch(["-appAppearance.v1", "深色", "-AppleInterfaceStyle", "Dark", "-UIPreferredContentSizeCategoryName",
                      "UICTContentSizeCategoryAccessibilityXL"])
    app.tabBars.buttons["我的"].tap()
    let library = app.buttons["library.books"]
    XCTAssertTrue(library.waitForExistence(timeout: 8))
    capture("06-library-large-dark", app)
    library.tap()
    XCTAssertTrue(app.navigationBars["本地书库"].waitForExistence(timeout: 8))
  }

  @MainActor
  func testEmptyNovelShelfUsesOneCompactLabeledImportEntry() throws {
    let app = launch()
    app.tabBars.buttons["我的"].tap()
    app.buttons["library.books"].tap()
    let empty = app.staticTexts["书库为空"]
    XCTAssertTrue(empty.waitForExistence(timeout: 12), "Run this case on an empty local novel shelf.")
    let imports = app.buttons.matching(identifier: "shelf.import")
    XCTAssertEqual(imports.count, 1)
    let button = imports.firstMatch
    XCTAssertTrue(button.isHittable)
    XCTAssertTrue(button.label.contains("导入 TXT"))
    XCTAssertLessThan(button.frame.height, 78)
    XCTAssertFalse(app.searchFields.firstMatch.exists)
    capture("16-novel-shelf-empty", app)
    button.press(forDuration: 0.14)
    XCTAssertTrue(app.buttons["选择 TXT 文件"].waitForExistence(timeout: 12))
    XCTAssertTrue(app.buttons["选择 TXT 文件夹"].exists)
  }

  @MainActor
  func testGuestIsTheDefaultAccountRow() {
    let app = launch()
    app.tabBars.buttons["我的"].tap()
    app.buttons["library.account"].tap()
    let guest = app.buttons["accounts.guest"]
    XCTAssertTrue(guest.waitForExistence(timeout: 8))
    XCTAssertEqual(guest.label, "访客")
    XCTAssertEqual(guest.value as? String, "当前浏览身份")
    XCTAssertFalse(app.buttons["切换为访客"].exists)
    guest.tap()
    XCTAssertFalse(app.alerts.firstMatch.exists)
    XCTAssertEqual(guest.value as? String, "当前浏览身份")
  }

  @MainActor
  func testEligibleSearchRatingAndRankingWaterfallOpenNativeDetail() {
    let app = launch(["--gallery-rated", "-showRestrictedRanking.v1", "NO"])
    let rank = app.tabBars.buttons["R-18"]
    XCTAssertFalse(rank.exists)
    app.tabBars.buttons["我的"].tap()
    app.buttons["library.settings"].tap()
    let setting = app.switches["settings.restrictedRanking"]
    if !setting.isHittable { app.swipeUp() }
    XCTAssertTrue(setting.waitForExistence(timeout: 8))
    setting.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
    XCTAssertTrue(rank.waitForExistence(timeout: 8))
    rank.tap()
    let first = app.buttons["eligible.artwork.18"]
    let second = app.buttons["eligible.artwork.26"]
    XCTAssertTrue(first.waitForExistence(timeout: 12))
    XCTAssertTrue(second.waitForExistence(timeout: 10))
    XCTAssertNotEqual(first.frame.minX.rounded(), second.frame.minX.rounded(), "Ranking should have waterfall columns")
    capture("rated-waterfall-fixture", app)
    first.tap()
    XCTAssertTrue(app.staticTexts["eligible.detail.title"].waitForExistence(timeout: 10))
    XCTAssertTrue(app.links["在 Pixiv 打开"].exists || app.buttons["在 Pixiv 打开"].exists)
    app.navigationBars.buttons.element(boundBy: 0).tap()

    app.tabBars.buttons["搜索"].tap()
    let field = app.textFields["search.query"]
    XCTAssertTrue(field.waitForExistence(timeout: 8))
    field.tap()
    field.typeText("scenery\n")
    XCTAssertTrue(app.buttons["artwork-17"].waitForExistence(timeout: 10))
    XCTAssertFalse(first.exists)

    func apply(_ mode: String) {
      app.buttons["search.filters"].tap()
      let rating = app.descendants(matching: .any).matching(identifier: "search.filters.rating").firstMatch
      for _ in 0..<7 where !rating.isHittable { app.swipeUp() }
      XCTAssertTrue(rating.isHittable)
      rating.tap()
      let option = app.buttons[mode]
      XCTAssertTrue(option.waitForExistence(timeout: 8))
      option.tap()
      app.buttons["search.filters.apply"].tap()
    }
    apply("包含 R-18")
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    XCTAssertTrue(app.buttons["eligible.artwork.17"].exists)
    XCTAssertFalse(app.buttons["eligible.artwork.27"].exists)
    apply("仅 R-18")
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["eligible.artwork.17"].exists)
    XCTAssertFalse(app.buttons["eligible.artwork.27"].exists)

    // Page one is all-age or another classification; no footer gesture is made.
    app.buttons["search.editQuery"].tap()
    XCTAssertTrue(field.waitForExistence(timeout: 8))
    app.buttons["search.clearDraft"].tap()
    field.tap()
    field.typeText("late scenery\n")
    XCTAssertEqual(app.staticTexts["search.committedQuery"].label, "late scenery")
    XCTAssertTrue(first.waitForExistence(timeout: 12), "Eligible search should find the first match on page two")
    XCTAssertFalse(app.buttons["eligible.artwork.17"].exists)
    XCTAssertFalse(app.buttons["eligible.artwork.27"].exists)

    // Return to the original fixture before checking the safe fallback.
    app.buttons["search.editQuery"].tap()
    XCTAssertTrue(field.waitForExistence(timeout: 8))
    app.buttons["search.clearDraft"].tap()
    field.tap()
    field.typeText("scenery\n")
    XCTAssertTrue(first.waitForExistence(timeout: 10))

    app.tabBars.buttons["我的"].tap()
    if !setting.exists { app.buttons["library.settings"].tap() }
    if !setting.isHittable { app.swipeUp() }
    setting.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.5)).tap()
    XCTAssertFalse(rank.exists)
    app.tabBars.buttons["搜索"].tap()
    XCTAssertTrue(app.buttons["artwork-17"].waitForExistence(timeout: 10))
    XCTAssertFalse(first.exists)
  }

  @MainActor
  func testSettingsExposeMigrationAndOptInRankingTab() {
    let app = launch()
    let tab = app.tabBars.buttons["R-18"]
    XCTAssertFalse(tab.exists)
    XCTAssertEqual(app.tabBars.buttons.count, 4)
    app.tabBars.buttons["我的"].tap()
    app.buttons["library.settings"].tap()
    XCTAssertTrue(app.buttons["migration.open"].waitForExistence(timeout: 8))
    let setting = app.switches["settings.restrictedRanking"]
    if !setting.isHittable { app.swipeUp() }
    XCTAssertTrue(setting.waitForExistence(timeout: 8))
    XCTAssertEqual(setting.value as? String, "0")
    // SwiftUI exposes the whole form row as a switch, but only the trailing
    // UISwitch hit zone changes its value on the native iOS 26 test device.
    setting.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.50)).tap()
    XCTAssertEqual(setting.value as? String, "1", app.debugDescription)
    XCTAssertTrue(tab.waitForExistence(timeout: 12), app.debugDescription)
    XCTAssertEqual(app.tabBars.buttons.count, 5)
    tab.tap()
    XCTAssertTrue(app.navigationBars["R-18 排行"].waitForExistence(timeout: 12))
    XCTAssertTrue(app.staticTexts["请先登录 Pixiv"].exists)
    app.tabBars.buttons["我的"].tap()
    if !setting.exists { app.buttons["library.settings"].tap() }
    if !setting.isHittable { app.swipeUp() }
    setting.coordinate(withNormalizedOffset: CGVector(dx: 0.88, dy: 0.50)).tap()
    XCTAssertEqual(setting.value as? String, "0", app.debugDescription)
    XCTAssertFalse(tab.exists)
  }

  @MainActor
  func testPinnedSearchRestoresFiltersAfterRelaunch() {
    let app = launch()
    let searchTab = app.tabBars.buttons["搜索"]
    XCTAssertTrue(searchTab.waitForExistence(timeout: 12))
    searchTab.tap()
    let field = app.textFields["search.query"]
    XCTAssertTrue(field.waitForExistence(timeout: 8))
    field.tap()
    field.typeText("sunset harbor\n")
    let pin = app.buttons["search.pinQuery"]
    XCTAssertTrue(pin.waitForExistence(timeout: 10))
    let filters = app.buttons["search.filters"]
    filters.tap()
    let dateMenu = app.buttons["search.filters.datePresets"]
    XCTAssertTrue(dateMenu.waitForExistence(timeout: 5))
    XCTAssertGreaterThanOrEqual(dateMenu.frame.width, app.frame.width * 0.8)
    XCTAssertGreaterThanOrEqual(dateMenu.frame.height, 44)
    // Keep tapping the center of the entire advertised row, not its text.
    dateMenu.tap()
    let week = app.buttons.matching(NSPredicate(
      format: "identifier == %@ OR label == %@", "search.filters.recentWeek", "最近 7 天")).firstMatch
    XCTAssertTrue(week.waitForExistence(timeout: 8), app.debugDescription)
    week.tap()
    XCTAssertTrue(dateMenu.waitForExistence(timeout: 8))
    XCTAssertEqual(dateMenu.value as? String, "最近 7 天")
    app.buttons["search.filters.apply"].tap()
    XCTAssertTrue(pin.waitForExistence(timeout: 8))
    XCTAssertEqual(filters.value as? String, "已启用筛选")
    if !pin.isSelected { pin.tap() }
    XCTAssertTrue(pin.isSelected)
    app.terminate()
    app.launch()
    XCTAssertTrue(searchTab.waitForExistence(timeout: 12))
    searchTab.tap()
    let pinnedRow = app.buttons["search.entry.sunset harbor"]
    XCTAssertTrue(pinnedRow.waitForExistence(timeout: 8))
    pinnedRow.tap()
    XCTAssertTrue(pin.waitForExistence(timeout: 10))
    XCTAssertTrue(pin.isSelected)
    XCTAssertEqual(filters.value as? String, "已启用筛选")
    XCTAssertEqual(app.staticTexts["search.committedQuery"].label, "sunset harbor")
    XCTAssertFalse(field.exists)
    capture("26-restored-search-filters", app)
    filters.tap()
    XCTAssertTrue(dateMenu.waitForExistence(timeout: 8))
    XCTAssertEqual(dateMenu.value as? String, "最近 7 天")
    capture("26b-restored-week", app)
    app.buttons["search.filters.cancel"].tap()
    pin.tap()
    XCTAssertFalse(pin.isSelected)
  }

  @MainActor
  func testMultiWordSearchStaysInOneEditableField() {
    let app = launch()
    app.tabBars.buttons["搜索"].tap()
    let field = app.textFields["search.query"]
    XCTAssertTrue(field.waitForExistence(timeout: 8))
    field.tap()
    field.typeText("coast clouds\n")
    XCTAssertTrue(app.buttons["search.pinQuery"].waitForExistence(timeout: 10))
    XCTAssertEqual(app.staticTexts["search.committedQuery"].label, "coast clouds")
    XCTAssertFalse(field.exists)
    app.buttons["search.editQuery"].tap()
    XCTAssertTrue(field.waitForExistence(timeout: 8))
    XCTAssertEqual(field.value as? String, "coast clouds")
    XCTAssertFalse(app.buttons["search.term.coast"].exists)
    XCTAssertFalse(app.buttons["search.removeTerm.clouds"].exists)
    XCTAssertFalse(app.alerts.firstMatch.exists)
  }

  @MainActor
  func testMigrationRecognizesLegacyBackupAndLoginConfigurationInOnePlace() throws {
    guard ProcessInfo.processInfo.environment["EXPECT_LOGIN_FIXTURE"] == "1" else {
      throw XCTSkip("This test requires the migration fixtures in Files.")
    }
    let app = launch()
    app.tabBars.buttons["我的"].tap()
    app.buttons["migration.open"].tap()
    XCTAssertTrue(app.navigationBars["导入与迁移"].waitForExistence(timeout: 8))
    let choose = app.buttons["migration.choose"]
    choose.tap()
    selectFile("ShaftBackup5-Example", in: app)
    let restore = app.buttons["migration.restore"]
    XCTAssertTrue(restore.waitForExistence(timeout: 12))
    XCTAssertEqual(restore.label, "恢复全部")
    let firstAccount = app.buttons["migration.account.7000000000002"]
    XCTAssertTrue(firstAccount.waitForExistence(timeout: 8))
    XCTAssertTrue(firstAccount.label.contains("迁移测试账号"))
    XCTAssertTrue(app.buttons["migration.account.7000000000003"].label.contains("第二个测试账号"))
    capture("11-migration-backup", app)

    firstAccount.tap()
    let manual = app.buttons["手动填写配置"]
    XCTAssertTrue(manual.waitForExistence(timeout: 8))
    manual.tap()
    let save = app.buttons["loginConfig.save"]
    XCTAssertTrue(save.waitForExistence(timeout: 8))
    XCTAssertEqual(save.label, "保存本机配置")
    app.buttons["migration.cancelConfiguration"].tap()
    XCTAssertTrue(restore.waitForExistence(timeout: 8))

    choose.tap()
    selectFile("ShaftLogin-Example", in: app)
    let client = app.staticTexts["migration.clientID"]
    XCTAssertTrue(client.waitForExistence(timeout: 8))
    XCTAssertTrue(client.label.contains("fixture-only-client"))
    XCTAssertTrue(restore.isEnabled)
    if !firstAccount.isHittable { app.swipeUp() }
    XCTAssertTrue(firstAccount.isHittable)
    firstAccount.tap()
    XCTAssertTrue(app.buttons["确认恢复"].waitForExistence(timeout: 8))
    app.buttons["取消"].tap()

    if !choose.isHittable { app.swipeDown() }
    choose.tap()
    let cancel = filePickerClose(in: app)
    XCTAssertTrue(cancel.waitForExistence(timeout: 30))
    cancel.tap()
    XCTAssertTrue(restore.waitForExistence(timeout: 8))
    XCTAssertTrue(client.label.contains("fixture-only-client"))
    XCTAssertTrue(firstAccount.exists)
    XCTAssertFalse(app.alerts.firstMatch.exists)
  }

  @MainActor
  func testZLocalMigrationKeepsPendingAccountsAfterRestoringCollection() throws {
    guard ProcessInfo.processInfo.environment["EXPECT_LOGIN_FIXTURE"] == "1" else {
      throw XCTSkip("This test requires the legacy Shaft fixture in Files.")
    }
    let app = launch()
    app.tabBars.buttons["我的"].tap()
    app.buttons["library.account"].tap()
    XCTAssertTrue(app.navigationBars["登录 Pixiv"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.buttons["migration.open"].exists)
    app.buttons["accounts.qrLogin"].tap()
    XCTAssertTrue(app.navigationBars["扫码或 PIN 登录"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.buttons["qrLogin.configure"].waitForExistence(timeout: 8))
    app.buttons["qrLogin.configure"].tap()
    XCTAssertTrue(app.navigationBars["Pixiv 登录配置"].waitForExistence(timeout: 8))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.buttons["library.settings"].tap()
    let backupSettings = app.buttons["备份与 WebDAV"]
    if !backupSettings.isHittable { app.swipeUp() }
    XCTAssertTrue(backupSettings.waitForExistence(timeout: 8))
    backupSettings.tap()
    XCTAssertTrue(app.navigationBars["备份与 WebDAV"].waitForExistence(timeout: 8))
    XCTAssertFalse(app.buttons["migration.open"].exists)
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.buttons["migration.open"].tap()
    XCTAssertTrue(app.navigationBars["导入与迁移"].waitForExistence(timeout: 8))
    app.buttons["migration.transfer"].tap()
    XCTAssertTrue(app.navigationBars["接收换机资料"].waitForExistence(timeout: 8))
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.buttons["migration.choose"].tap()
    selectFile("ShaftBackup5-Example", in: app)
    let review = app.buttons["migration.restore"]
    XCTAssertTrue(review.waitForExistence(timeout: 8))
    XCTAssertEqual(review.label, "恢复全部")
    review.tap()
    XCTAssertTrue(app.buttons["确认恢复"].waitForExistence(timeout: 8))
    app.buttons["确认恢复"].tap()
    XCTAssertTrue(app.staticTexts["本机数据已恢复"].waitForExistence(timeout: 12))
    let configure = app.buttons["migration.configure"]
    XCTAssertTrue(configure.isHittable)
    XCTAssertTrue(app.staticTexts["3 个账号待恢复"].exists)
    capture("12-migration-configuration", app)
    let firstAccount = app.buttons["migration.account.7000000000002"]
    if !firstAccount.isHittable { app.swipeUp() }
    XCTAssertTrue(firstAccount.isHittable)
    firstAccount.tap()
    XCTAssertTrue(app.buttons["手动填写配置"].waitForExistence(timeout: 8))
    app.buttons["手动填写配置"].tap()
    XCTAssertTrue(app.navigationBars["Pixiv 登录配置"].waitForExistence(timeout: 8))
    XCTAssertTrue(app.textFields["loginConfig.clientID"].exists)
    XCTAssertTrue(app.secureTextFields["loginConfig.secret"].exists)
    XCTAssertTrue(app.secureTextFields["loginConfig.salt"].exists)
    let save = app.buttons["loginConfig.save"]
    XCTAssertEqual(save.label, "保存并恢复账号")
    XCTAssertFalse(save.isEnabled)
    app.buttons["migration.cancelConfiguration"].tap()
    XCTAssertTrue(configure.waitForExistence(timeout: 8))

    configure.tap()
    XCTAssertTrue(app.buttons["选择配置文件"].waitForExistence(timeout: 8))
    app.buttons["选择配置文件"].tap()
    selectFile("ShaftLogin-Example", in: app)
    XCTAssertTrue(review.waitForExistence(timeout: 12))
    XCTAssertEqual(review.label, "保存配置并恢复账号")
    if !app.staticTexts["本机数据已恢复"].isHittable { app.swipeDown() }
    XCTAssertTrue(firstAccount.exists)
    XCTAssertTrue(app.staticTexts["本机数据已恢复"].exists)
    app.navigationBars.buttons.element(boundBy: 0).tap()
    app.buttons["library.settings"].tap()
    XCTAssertTrue(app.buttons["settings.appearance.dark"].isSelected)
    app.navigationBars.buttons.element(boundBy: 0).tap()
    let collections = app.buttons["library.savedCollections"]
    if !collections.isHittable { app.swipeUp() }
    XCTAssertTrue(collections.isHittable)
    collections.tap()
    app.buttons.containing(.staticText, identifier: "迁移测试精华").firstMatch.tap()
    XCTAssertTrue(app.staticTexts["示例作品"].waitForExistence(timeout: 8))

    app.terminate()
    app.launch()
    app.tabBars.buttons["我的"].tap()
    let resume = app.buttons["migration.open"]
    XCTAssertTrue(resume.waitForExistence(timeout: 8))
    resume.tap()
    XCTAssertTrue(configure.waitForExistence(timeout: 8))
    XCTAssertTrue(app.staticTexts["3 个账号待恢复"].exists)
    XCTAssertTrue(firstAccount.exists)
    XCTAssertTrue(app.buttons["migration.account.7000000000004"].exists)
    capture("13-migration-resume", app)
    app.buttons["migration.discard"].tap()
    app.buttons["确认移除"].tap()
    XCTAssertTrue(configure.waitForNonExistence(timeout: 8))
    XCTAssertFalse(firstAccount.exists)
  }

  @MainActor
  private func filePickerClose(in app: XCUIApplication) -> XCUIElement {
    app.buttons.matching(NSPredicate(format: "label IN %@", ["Cancel", "取消", "Close", "关闭"])).firstMatch
  }

  @MainActor
  private func selectFile(_ name: String, in app: XCUIApplication) {
    XCTAssertTrue(filePickerClose(in: app).waitForExistence(timeout: 30))
    let elements = app.descendants(matching: .any)
    let file = elements.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
    let local = elements.matching(NSPredicate(
      format: "label CONTAINS[c] 'On My iPhone' OR label CONTAINS '我的 iPhone' OR label CONTAINS '我的iPhone'"
    )).firstMatch
    let browse = app.buttons.matching(NSPredicate(format: "label IN %@", ["Browse", "浏览", "瀏覽"])).firstMatch
    // Files may open on Recents, in a folder, or on its list of storage locations.
    for _ in 0..<2 {
      if file.exists || local.exists { break }
      guard browse.exists && browse.isHittable else { break }
      browse.tap()
    }
    if !file.exists && local.waitForExistence(timeout: 5) { local.tap() }
    XCTAssertTrue(file.waitForExistence(timeout: 12), "Files must list the synthetic JSON on the device.")
    file.tap()
  }

  @MainActor
  func testOfflineArtworkDetailAndViewer() throws {
    let app = launch()
    app.tabBars.buttons["我的"].tap()
    let saved = app.buttons["library.savedWorks"]
    XCTAssertTrue(saved.waitForExistence(timeout: 8))
    saved.tap()
    let artwork = app.buttons["artwork-\(offlineArtworkID)"]
    if !artwork.waitForExistence(timeout: 5) {
      if ProcessInfo.processInfo.environment["EXPECT_LOCAL_BOOK"] == "1" {
        XCTFail("Missing prepared read-later artwork")
      } else {
        throw XCTSkip("Run prepare-library.py to exercise the local artwork detail and viewer.")
      }
      return
    }
    XCTAssertTrue(app.buttons["saved.batch"].exists)
    capture("14-saved-works", app)
    // Tap the exact area once occupied by the second action, just left of
    // the heart. It should now open the artwork instead of the related sheet.
    let heart = app.buttons["artwork.quickBookmark.\(offlineArtworkID)"]
    XCTAssertTrue(heart.waitForExistence(timeout: 8))
    let point = heart.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0.5))
    point.withOffset(CGVector(dx: -22, dy: 0)).tap()
    XCTAssertTrue(app.navigationBars["作品"].waitForExistence(timeout: 15), app.debugDescription)
    let preview = app.buttons["artwork.preview"]
    XCTAssertTrue(preview.waitForExistence(timeout: 15), app.debugDescription)
    let later = app.buttons["artwork.later"]
    XCTAssertEqual(later.value as? String, "已加入")
    let firstThumbnail = app.buttons["artwork.thumbnail.0"]
    let secondThumbnail = app.buttons["artwork.thumbnail.1"]
    XCTAssertTrue(firstThumbnail.waitForExistence(timeout: 8))
    XCTAssertTrue(firstThumbnail.isSelected)
    capture("09-artwork", app)
    secondThumbnail.tap()
    XCTAssertTrue(secondThumbnail.isSelected)
    XCTAssertEqual(preview.label, "打开第 2 页大图")
    preview.tap()
    let directory = app.buttons["viewer.pages"]
    XCTAssertTrue(directory.waitForExistence(timeout: 8))
    XCTAssertEqual(directory.value as? String, "第 2 页，共 2 页")
    let tools = app.buttons["viewer.tools"]
    XCTAssertTrue(tools.waitForExistence(timeout: 8))
    XCTAssertTrue(app.buttons["viewer.export"].isHittable)
    capture("10-artwork-viewer", app)
    directory.tap()
    XCTAssertTrue(app.navigationBars["跳转到页码"].waitForExistence(timeout: 8))
    app.buttons["viewer.page.0"].tap()
    XCTAssertTrue(directory.waitForExistence(timeout: 8))
    XCTAssertEqual(directory.value as? String, "第 1 页，共 2 页")
    tools.tap()
    app.buttons["制作壁纸"].tap()
    let wallpaper = app.navigationBars["制作壁纸"]
    XCTAssertTrue(wallpaper.waitForExistence(timeout: 8))
    wallpaper.buttons["关闭"].tap()
    app.buttons["viewer.close"].tap()
    XCTAssertTrue(firstThumbnail.waitForExistence(timeout: 8))
    XCTAssertTrue(firstThumbnail.isSelected)
    XCTAssertEqual(preview.label, "打开第 1 页大图")
    app.buttons["artwork.download"].tap()
    XCTAssertTrue(app.navigationBars["下载"].waitForExistence(timeout: 8))
    let downloadPreview = app.descendants(matching: .any)["download.preview.\(offlineArtworkID)"].firstMatch
    XCTAssertTrue(downloadPreview.isHittable)
    XCTAssertEqual(downloadPreview.label, "离线查看，神奈川冲浪里")
    downloadPreview.tap()
    XCTAssertTrue(app.navigationBars["神奈川冲浪里"].waitForExistence(timeout: 8))
    let close = app.buttons["download.preview.close"]
    XCTAssertTrue(close.waitForExistence(timeout: 8))
    close.tap()
    XCTAssertTrue(downloadPreview.waitForExistence(timeout: 8))
    let actions = ["wallpaper", "photos", "share"].map { app.buttons["download.\($0).\(offlineArtworkID)"] }
    for button in actions {
      XCTAssertTrue(button.isHittable)
      XCTAssertGreaterThanOrEqual(button.frame.height, 44)
      XCTAssertEqual(button.frame.midY, actions[0].frame.midY, accuracy: 1)
    }
    XCTAssertFalse(actions[0].frame.intersects(actions[1].frame))
    XCTAssertFalse(actions[1].frame.intersects(actions[2].frame))
    capture("15-downloads", app)
    app.buttons["download.options"].tap()
    let links = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "导出原图链接")).firstMatch
    XCTAssertTrue(links.waitForExistence(timeout: 8))
    links.tap()
    XCTAssertTrue(app.buttons["download.links.save"].waitForExistence(timeout: 8))
    app.buttons["download.links.close"].tap()
  }

  @MainActor
  func testResumeLocalNovelAfterRelaunch() throws {
    let app = launch()
    app.tabBars.buttons["小说"].tap()
    app.buttons["novels.books"].tap()
    let book = app.buttons.containing(.staticText, identifier: "海边手记").firstMatch
    let seeded = app.descendants(matching: .any)["shelf.ui-reading-test"].firstMatch
    if !seeded.waitForExistence(timeout: 5), !book.exists {
      if ProcessInfo.processInfo.environment["EXPECT_LOCAL_BOOK"] == "1" {
        XCTFail("Missing prepared simulator book")
      } else {
        throw XCTSkip("Run prepare-library.py on the simulator app container to exercise offline reading.")
      }
      return
    }
    (seeded.exists ? seeded : book).tap()
    XCTAssertTrue(app.navigationBars["海边手记"].waitForExistence(timeout: 8))
    let progress = app.staticTexts["reader.progress"]
    XCTAssertTrue(progress.waitForExistence(timeout: 8))
    let bookmark = app.buttons["reader.bookmark"]
    XCTAssertTrue(bookmark.isHittable)
    let originalLabel = bookmark.label
    bookmark.tap()
    XCTAssertNotEqual(bookmark.label, originalLabel)
    bookmark.tap()
    XCTAssertEqual(bookmark.label, originalLabel)
    let start = progress.label
    app.swipeUp()
    let moved = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label != %@", start), object: progress)
    XCTAssertEqual(XCTWaiter.wait(for: [moved], timeout: 6), .completed)
    let savedPosition = progress.label
    app.terminate()
    app.launch()
    app.tabBars.buttons["小说"].tap()
    let resume = app.buttons["novels.resume"]
    XCTAssertTrue(resume.waitForExistence(timeout: 8))
    capture("07-novels-resume", app)
    resume.tap()
    XCTAssertTrue(app.navigationBars["海边手记"].waitForExistence(timeout: 8))
    let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", savedPosition), object: progress)
    XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 8), .completed)
    let find = app.buttons["reader.search"]
    XCTAssertTrue(find.waitForExistence(timeout: 8))
    find.tap()
    let query = app.textFields["reader.search.query"]
    XCTAssertTrue(query.waitForExistence(timeout: 8))
    query.tap()
    query.typeText("30\n")
    XCTAssertTrue(app.buttons["reader.search.results"].waitForExistence(timeout: 8))
    capture("16-novel-search", app)
    app.buttons["reader.search.return"].tap()
    XCTAssertTrue(find.waitForExistence(timeout: 8))
  }

  @MainActor
  func testSaveWallpaperFromOfflineDownload() throws {
    let app = launch()
    app.tabBars.buttons["我的"].tap()
    app.buttons["library.downloads"].tap()
    let wallpaper = app.buttons["download.wallpaper.\(offlineArtworkID)"]
    if !wallpaper.waitForExistence(timeout: 6) {
      if ProcessInfo.processInfo.environment["EXPECT_LOCAL_BOOK"] == "1" {
        XCTFail("Missing prepared simulator artwork")
      } else {
        throw XCTSkip("The offline artwork fixture is required.")
      }
      return
    }
    wallpaper.tap()
    XCTAssertTrue(app.buttons["保存到照片"].waitForExistence(timeout: 8))
    app.buttons["横屏"].tap()
    capture("08-wallpaper-offline", app)
    let save = app.buttons["保存到照片"]
    if !save.isHittable { app.swipeUp() }
    save.tap()
    XCTAssertTrue(app.alerts.staticTexts.containing(NSPredicate(format: "label CONTAINS %@", "已保存到")).firstMatch
      .waitForExistence(timeout: 12))
  }

  @MainActor
  func testWidgetLinksOpenTheRequestedFeed() async throws {
    let app = launch()
    app.terminate()
    try await openWidgetFeed("rankings", in: app, destination: app.navigationBars["排行榜"])
    try await openWidgetFeed("recommendations", in: app, destination: app.buttons["discover.explore"])
  }

  @MainActor
  private func openWidgetFeed(_ feed: String, in app: XCUIApplication, destination: XCUIElement) async throws {
    if let port = ProcessInfo.processInfo.environment["WIDGET_HANDOFF_PORT"] {
      let service = try XCTUnwrap(URL(string: "http://127.0.0.1:\(port)/\(feed)"))
      var request = URLRequest(url: service, timeoutInterval: 25)
      request.httpMethod = "POST"
      let (_, response) = try await URLSession.shared.data(for: request)
      XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204, "CoreSimulator must accept the widget URL")
    } else {
      app.open(try XCTUnwrap(URL(string: "pixshaft://browse/\(feed)")))
    }
    let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
    let labels = NSPredicate(format: "label IN %@", ["Open", "打开", "開啟"])
    let systemOpen = springboard.buttons.matching(labels).firstMatch
    let appOpen = app.alerts.buttons.matching(labels).firstMatch
    let deadline = Date.now.addingTimeInterval(35)
    repeat {
      if systemOpen.exists { systemOpen.tap() }
      if app.state == .runningForeground {
        if appOpen.exists { appOpen.tap() }
        if destination.exists { return }
      }
      try await Task.sleep(for: .milliseconds(400))
    } while Date.now < deadline
    XCTFail("The system opened \(feed) but the requested PixShaft screen did not appear")
  }

  @MainActor
  func testUnifiedSearchFocusRecentAndOfficialLinks() {
    let app = launch(["--gallery-rated"])
    app.tabBars.buttons["搜索"].tap()
    let field = app.textFields["search.query"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    XCTAssertFalse(app.buttons["search.paste"].exists)
    field.tap()
    field.typeText("harbor clouds\n")
    XCTAssertTrue(app.buttons["artwork-17"].waitForExistence(timeout: 12))
    let committed = app.staticTexts["search.committedQuery"]
    XCTAssertTrue(committed.exists)
    XCTAssertEqual(committed.label, "harbor clouds")
    XCTAssertFalse(app.buttons["search.entry.harbor clouds"].exists)
    XCTAssertFalse(field.exists)
    app.buttons["search.editQuery"].tap()
    XCTAssertTrue(field.waitForExistence(timeout: 8))
    func replace(_ current: String, with next: String) {
      XCTAssertEqual(field.value as? String, current)
      // A tap in a focused, horizontally scrolled TextField can put the
      // insertion point in the middle of the URL. Exercise the public clear
      // affordance, then type at the one unambiguous position.
      let clear = app.buttons["search.clearDraft"]
      XCTAssertTrue(clear.waitForExistence(timeout: 5))
      clear.tap()
      XCTAssertTrue(clear.waitForNonExistence(timeout: 5))
      field.tap()
      field.typeText(next)
      XCTAssertEqual(field.value as? String, next)
    }
    replace("harbor clouds", with: "new draft")
    let recent = app.buttons["search.focusedRecent.harbor clouds"]
    XCTAssertTrue(recent.waitForExistence(timeout: 8))
    capture("29a-recent-with-draft", app)
    recent.tap()
    XCTAssertTrue(app.buttons["artwork-17"].waitForExistence(timeout: 10))
    XCTAssertFalse(field.exists)
    XCTAssertEqual(committed.label, "harbor clouds")
    XCTAssertFalse(app.buttons["search.focusedRecent.harbor clouds"].exists)

    capture("29b-search-committed", app)

    let disallowed = "https://www.pixiv.net.example.org/en/artworks/17"
    app.buttons["search.editQuery"].tap()
    XCTAssertTrue(field.waitForExistence(timeout: 8))
    replace("harbor clouds", with: disallowed)
    XCTAssertFalse(app.buttons["search.openPixivLink"].exists)
    field.typeText("\n")
    let rejection = app.alerts["无法识别链接"]
    XCTAssertTrue(rejection.waitForExistence(timeout: 8))
    rejection.buttons["好"].tap()
    XCTAssertTrue(app.navigationBars["搜索"].exists)

    let official = "https://www.pixiv.net/en/artworks/17"
    replace(disallowed, with: official)
    XCTAssertTrue(app.navigationBars["搜索"].exists, "Typing should not navigate")
    let open = app.buttons["search.openPixivLink"]
    XCTAssertTrue(open.waitForExistence(timeout: 8))
    capture("29c-link-ready", app)
    open.tap()
    XCTAssertTrue(app.navigationBars["作品"].waitForExistence(timeout: 12))
  }

  @MainActor
  func testSearchWaterfallLoadsTheNextPageBeforeTheEnd() async throws {
    try requireSearchRunway()
    let app = searchRunwayApp()
    try await exerciseSearchRunway(app, prefix: "33-ahead", gated: false)
  }

  @MainActor
  func testSearchWaterfallFooterBaseline() async throws {
    try requireSearchRunway()
    let app = searchRunwayApp(extra: ["--search-runway-off"])
    try await exerciseSearchRunway(app, prefix: "33-baseline", gated: false)
  }

  @MainActor
  func testEligibleSearchWaterfallPrimesTheNextEligiblePage() async throws {
    try requireSearchRunway()
    let app = searchRunwayApp(extra: ["--search-runway-gated", "-showRestrictedRanking.v1", "YES"])
    app.buttons["search.filters"].tap()
    let rating = app.descendants(matching: .any).matching(identifier: "search.filters.rating").firstMatch
    for _ in 0..<7 where !rating.isHittable { app.swipeUp() }
    XCTAssertTrue(rating.isHittable)
    rating.tap()
    let choice = app.buttons["仅 R-18"]
    XCTAssertTrue(choice.waitForExistence(timeout: 8))
    choice.tap()
    app.buttons["search.filters.apply"].tap()
    try await exerciseSearchRunway(app, prefix: "33-eligible", gated: true)
  }

  @MainActor
  func testLeavingSearchCancelsItsPendingNextPage() async throws {
    try requireSearchRunway()
    let app = searchRunwayApp(extra: ["--search-runway-stale"])
    searchRunwaySubmit("coastal runway", in: app)
    XCTAssertTrue(app.buttons["artwork-101"].waitForExistence(timeout: 12))
    // Enter the runway, then return to the search header while the server
    // keeps page 2 in flight. The outgoing query must not append later.
    for _ in 0..<3 { fastSearchSwipe(app, from: 0.83, to: 0.27) }
    let revise = app.buttons["search.editQuery"]
    for _ in 0..<5 where !revise.isHittable { fastSearchSwipe(app, from: 0.27, to: 0.83) }
    XCTAssertTrue(revise.isHittable)
    revise.tap()
    let clear = app.buttons["search.clearDraft"]
    XCTAssertTrue(clear.waitForExistence(timeout: 8))
    clear.tap()
    searchRunwaySubmit("quiet shelf", in: app)
    let new = app.buttons["artwork-301"]
    XCTAssertTrue(new.waitForExistence(timeout: 12))
    XCTAssertFalse(app.buttons["artwork-201"].exists)
    try await Task.sleep(for: .milliseconds(600))
    XCTAssertEqual(app.staticTexts["search.committedQuery"].label, "quiet shelf")
    capture("33-stale-query-kept-out", app)
  }

  private func requireSearchRunway() throws {
    guard ProcessInfo.processInfo.environment["EXPECT_SEARCH_RUNWAY"] == "1" else {
      throw XCTSkip("Requires the offline Search tap, delayed cursor and thumbnail fixture.")
    }
  }

  @MainActor
  private func searchRunwayApp(extra: [String] = []) -> XCUIApplication {
    let app = launch(["--gallery-search-runway"] + extra)
    let tab = app.tabBars.buttons["搜索"]
    XCTAssertTrue(tab.waitForExistence(timeout: 12))
    tab.tap()
    return app
  }

  @MainActor
  private func searchRunwaySubmit(_ word: String, in app: XCUIApplication) {
    let field = app.textFields["search.query"]
    XCTAssertTrue(field.waitForExistence(timeout: 10))
    field.tap()
    field.typeText(word + "\n")
    XCTAssertTrue(app.staticTexts["search.committedQuery"].waitForExistence(timeout: 8))
  }

  @MainActor
  private func fastSearchSwipe(_ app: XCUIApplication, from: CGFloat, to: CGFloat) {
    // The center gutter doesn't start a long press on an artwork control.
    let start = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: from))
    let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: to))
    start.press(forDuration: 0.04, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0.055)
  }

  @MainActor
  private func exerciseSearchRunway(_ app: XCUIApplication, prefix: String, gated: Bool) async throws {
    let card = gated ? "eligible.artwork." : "artwork-"
    searchRunwaySubmit("scenic runway", in: app)
    XCTAssertTrue(app.buttons[card + "101"].waitForExistence(timeout: 12))
    if gated { XCTAssertFalse(app.buttons["artwork-101"].exists) }
    capture(prefix + "-first", app)
    let next = app.buttons[card + "201"]
    for _ in 0..<8 {
      if next.exists && next.isHittable { break }
      fastSearchSwipe(app, from: 0.83, to: 0.25)
    }
    XCTAssertTrue(next.waitForExistence(timeout: 12), "Must append a unique second page via a real scroll")
    // If the natural deceleration went a little further, scroll back to the seam.
    for _ in 0..<2 where !next.isHittable { fastSearchSwipe(app, from: 0.26, to: 0.63) }
    XCTAssertTrue(next.isHittable)
    try await Task.sleep(for: .milliseconds(1550))
    XCTAssertFalse(app.buttons[card + "101"].isHittable, "Appending must not jump back to the first result")
    capture(prefix + "-seam", app)
  }

  @MainActor
  func testRatedWaterfallReusesDecodedReadingMotionAndNativeZoom() async throws {
    let app = launch(["--gallery-rated-motion", "-showRestrictedRanking.v1", "YES"])
    let rank = app.tabBars.buttons["R-18"]
    XCTAssertTrue(rank.waitForExistence(timeout: 10))
    rank.tap()
    let first = app.buttons["eligible.artwork.43"]
    let second = app.buttons["eligible.artwork.44"]
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    XCTAssertTrue(second.waitForExistence(timeout: 10))
    XCTAssertNotEqual(first.frame.minX.rounded(), second.frame.minX.rounded())
    try await Task.sleep(for: .milliseconds(1750))
    capture("rated-motion-origin", app)
    first.tap()
    XCTAssertTrue(app.staticTexts["eligible.detail.title"].waitForExistence(timeout: 10))
    try await Task.sleep(for: .milliseconds(600))
    capture("rated-motion-detail", app)
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    try await Task.sleep(for: .milliseconds(650))
    XCTAssertTrue(first.isHittable)
    capture("rated-motion-restored", app)
    glide(app, 0.83, 0.20)
    try await Task.sleep(for: .milliseconds(2650))
    capture("rated-motion-edge", app)
    for _ in 0..<2 {
      glide(app, 0.81, 0.21)
      try await Task.sleep(for: .milliseconds(540))
    }
    for _ in 0..<3 {
      glide(app, 0.20, 0.79)
      try await Task.sleep(for: .milliseconds(440))
    }
    if !first.exists || !first.isHittable { glide(app, 0.26, 0.54) }
    XCTAssertTrue(first.waitForExistence(timeout: 10))
    XCTAssertTrue(first.isHittable)
    capture("rated-motion-return", app)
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
