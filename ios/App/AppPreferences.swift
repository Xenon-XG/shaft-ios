import Foundation
import LocalAuthentication
import Observation
import PixShaftCore
import SwiftUI

enum AppAppearance: String, CaseIterable, Identifiable {
  case system = "跟随系统"
  case light = "浅色"
  case dark = "深色"
  var id: Self { self }

  var scheme: ColorScheme? {
    switch self {
    case .system: nil
    case .light: .light
    case .dark: .dark
    }
  }
}

enum AppAccent: String, CaseIterable, Identifiable {
  case rose = "玫瑰"
  case violet = "紫色"
  case teal = "青绿"
  case gold = "金色"
  var id: Self { self }
  var title: String { self == .rose ? "玫瑰粉" : rawValue }

  func color(in scheme: ColorScheme) -> Color {
    switch self {
    case .rose: ShaftTheme.accent
    case .violet: ShaftTheme.dynamic(light: 0x6A4BC5, dark: 0xC5AFFF)
    case .teal:
      scheme == .dark
        ? Color(red: 0.43, green: 0.83, blue: 0.77) : Color(red: 0.02, green: 0.41, blue: 0.37)
    case .gold:
      scheme == .dark
        ? Color(red: 1, green: 0.77, blue: 0.32) : Color(red: 0.55, green: 0.34, blue: 0.06)
    }
  }

  func foreground(in scheme: ColorScheme) -> Color {
    if self == .rose { return ShaftTheme.onAccent }
    return scheme == .dark ? Color(red: 0.11, green: 0.09, blue: 0.11) : .white
  }
}

enum AppImageSource: String, CaseIterable, Identifiable {
  case official = "Pixiv 官方"
  case cat = "pixiv.cat"
  case re = "pixiv.re"
  case nl = "pixiv.nl"
  case custom = "自定义反代"
  var id: Self { self }
}

@MainActor
@Observable
final class AppPreferences {
  var appearance: AppAppearance {
    didSet { UserDefaults.standard.set(appearance.rawValue, forKey: Keys.appearance) }
  }
  var accent: AppAccent {
    didSet { UserDefaults.standard.set(accent.rawValue, forKey: Keys.accent) }
  }
  var filter: ContentFilter {
    didSet {
      if filter != oldValue {
        filterRevision &+= 1
        if let data = try? JSONEncoder().encode(filter) {
          UserDefaults.standard.set(data, forKey: Keys.filter)
        }
      }
    }
  }

  var galleryLayout: GalleryLayout {
    didSet { UserDefaults.standard.set(galleryLayout.rawValue, forKey: Keys.galleryLayout) }
  }
  var galleryColumns: Int {
    didSet { UserDefaults.standard.set(galleryColumns, forKey: Keys.galleryColumns) }
  }

  var tabletTwoPane: Bool {
    didSet { UserDefaults.standard.set(tabletTwoPane, forKey: Keys.tabletTwoPane) }
  }
  var showsRestrictedRanking: Bool {
    didSet { UserDefaults.standard.set(showsRestrictedRanking, forKey: Keys.restrictedRanking) }
  }
  var imageSource: AppImageSource {
    didSet { UserDefaults.standard.set(imageSource.rawValue, forKey: Keys.imageSource) }
  }
  var imageProxy: String {
    didSet { UserDefaults.standard.set(imageProxy, forKey: Keys.imageProxy) }
  }

  var imageRoute: PixivImageRoute {
    switch imageSource {
    case .official: .official
    case .cat: .pixivCat
    case .re: .pixivRe
    case .nl: .pixivNL
    case .custom: PixivImageRoute(proxyURL: imageProxy) ?? .official
    }
  }

  private(set) var filterRevision = 0
  private(set) var lockEnabled: Bool
  private(set) var locked: Bool
  private(set) var authenticating = false
  #if DEBUG && targetEnvironment(simulator)
  @ObservationIgnored private var fixtureAttempts = 0
  #endif

  private enum Keys {
    static let appearance = "appAppearance.v1"
    static let accent = "appAccent.v1"
    static let filter = "contentFilter.v1"
    static let lock = "appLock.v1"
    static let galleryLayout = "galleryLayout.v1"
    static let galleryColumns = "galleryColumns.v1"
    static let tabletTwoPane = "tabletTwoPane.v1"
    static let restrictedRanking = "showRestrictedRanking.v1"
    static let imageSource = "networkImageSource.v1"
    static let imageProxy = "networkImageProxy.v1"
  }

  init() {
    let defaults = UserDefaults.standard
    appearance =
      defaults.string(forKey: Keys.appearance).flatMap(AppAppearance.init(rawValue:)) ?? .light
    accent = defaults.string(forKey: Keys.accent).flatMap(AppAccent.init(rawValue:)) ?? .rose
    filter =
      defaults.data(forKey: Keys.filter).flatMap {
        try? JSONDecoder().decode(ContentFilter.self, from: $0)
      } ?? ContentFilter()
    galleryLayout = defaults.string(forKey: Keys.galleryLayout).flatMap(GalleryLayout.init(rawValue:)) ?? .masonry
    galleryColumns = min(4, max(2, defaults.integer(forKey: Keys.galleryColumns)))
    tabletTwoPane = defaults.bool(forKey: Keys.tabletTwoPane)
    showsRestrictedRanking = defaults.bool(forKey: Keys.restrictedRanking)
    imageSource =
      defaults.string(forKey: Keys.imageSource).flatMap(AppImageSource.init(rawValue:)) ?? .official
    imageProxy = defaults.string(forKey: Keys.imageProxy) ?? ""
    let enablesLock = defaults.bool(forKey: Keys.lock)
    lockEnabled = enablesLock
    locked = enablesLock
  }

  func changeLock(to enabled: Bool) async throws {
    guard lockEnabled != enabled else { return }
    let reason = enabled ? "验证设备身份后启用 PixShaft 应用锁。" : "验证设备身份后关闭 PixShaft 应用锁。"
    guard try await authenticate(reason) else { return }
    lockEnabled = enabled
    locked = false
    UserDefaults.standard.set(enabled, forKey: Keys.lock)
  }

  func lockWhenBackgrounded() {
    #if DEBUG && targetEnvironment(simulator)
    GalleryMotionFixture.noteLifecycleBackground()
    #endif
    if lockEnabled { locked = true }
  }

  func unlock() async throws {
    guard locked else { return }
    if try await authenticate("验证设备身份以打开 PixShaft。") { locked = false }
  }

  private func authenticate(_ reason: String) async throws -> Bool {
    guard !authenticating else { return false }
    #if DEBUG && targetEnvironment(simulator)
    if let scenario = GalleryMotionFixture.lifecycleScenario {
      authenticating = true
      defer { authenticating = false }
      fixtureAttempts += 1
      try await Task.sleep(for: .milliseconds(180))
      let success = scenario != "lock" || fixtureAttempts > 1
      GalleryMotionFixture.note(success ? "authOK" : "authCancel", id: Int64(fixtureAttempts))
      return success
    }
    #endif
    let context = LAContext()
    var error: NSError?
    guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else {
      throw (error as (any Error)?) ?? CocoaError(.featureUnsupported)
    }
    authenticating = true
    defer { authenticating = false }
    do {
      return try await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
    } catch let error as LAError where error.code == .userCancel || error.code == .systemCancel {
      return false
    }
  }
}

struct AppLockScreen: View {
  @Environment(AppPreferences.self) private var preferences
  @State private var error: String?

  var body: some View {
    VStack(spacing: 16) {
      Image(systemName: "lock.circle.fill")
        .font(.system(size: 42))
        .accessibilityHidden(true)
      Text("PixShaft 已锁定").font(ShaftTheme.title(23, relativeTo: .title2))
      if let error {
        Text(error).font(.subheadline).multilineTextAlignment(.center)
      }
      Button {
        Task {
          error = nil
          do { try await preferences.unlock() } catch { self.error = error.localizedDescription }
        }
      } label: {
        if preferences.authenticating {
          ProgressView()
        } else {
          Label("解锁", systemImage: "lock.open")
        }
      }
      .buttonStyle(ShaftPrimaryButton())
      .disabled(preferences.authenticating)
      .accessibilityIdentifier("appLock.unlock")
    }
    .padding(24)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(ShaftTheme.background.ignoresSafeArea())
  }
}
