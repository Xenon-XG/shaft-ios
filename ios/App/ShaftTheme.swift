import SwiftUI
import UIKit

enum ShaftTheme {
  static let background = dynamic(light: 0xF8F7FC, dark: 0x101014)
  static let surface = dynamic(light: 0xFFFFFF, dark: 0x1B1A20)
  static let placeholder = dynamic(light: 0xF0EEF6, dark: 0x24222B)
  static let muted = dynamic(light: 0x716C80, dark: 0xB0A8BD)
  static let accent = dynamic(light: 0x6A4BC5, dark: 0xC5AFFF)
  static let onAccent = dynamic(light: 0xFFFFFF, dark: 0x30204E)
  static let border = dynamic(light: 0xE7E3EE, dark: 0x34303E)

  static func title(_ size: CGFloat, relativeTo style: Font.TextStyle) -> Font {
    .custom("Montserrat-SemiBold", size: size, relativeTo: style)
  }

  static func body(_ size: CGFloat, relativeTo style: Font.TextStyle) -> Font {
    .custom("Montserrat-Regular", size: size, relativeTo: style)
  }

  private static func dynamic(light: UInt32, dark: UInt32) -> Color {
    Color(
      uiColor: UIColor { traits in
        let hex = traits.userInterfaceStyle == .dark ? dark : light
        return UIColor(
          red: CGFloat((hex >> 16) & 255) / 255,
          green: CGFloat((hex >> 8) & 255) / 255,
          blue: CGFloat(hex & 255) / 255, alpha: 1)
      })
  }
}

struct ShaftPrimaryButton: ButtonStyle {
  @Environment(AppPreferences.self) private var preferences
  @Environment(\.colorScheme) private var scheme

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.headline)
      .multilineTextAlignment(.center)
      .padding(.horizontal, 20)
      .padding(.vertical, 10)
      .frame(minHeight: 48)
      .foregroundStyle(preferences.accent.foreground(in: scheme))
      .background(preferences.accent.color(in: scheme), in: Capsule())
      .opacity(configuration.isPressed ? 0.85 : 1)
  }
}

struct ShaftStatus: View {
  let title: String
  let icon: String
  var message: String?
  var retry: (() -> Void)?

  var body: some View {
    VStack(spacing: 12) {
      Image(systemName: icon)
        .font(.title2)
        .foregroundStyle(ShaftTheme.accent)
        .frame(width: 56, height: 56)
        .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 17))
        .accessibilityHidden(true)
      Text(title)
        .font(.headline)
        .multilineTextAlignment(.center)
      if let message {
        Text(message)
          .font(.subheadline)
          .foregroundStyle(ShaftTheme.muted)
          .multilineTextAlignment(.center)
      }
      if let retry {
        Button("重试", action: retry)
          .buttonStyle(ShaftPrimaryButton())
      }
    }
    .padding(24)
    .frame(maxWidth: .infinity)
  }
}

extension String {
  var plainPixivCaption: String {
    replacingOccurrences(of: #"(?i)<br\s*/?>"#, with: "\n", options: .regularExpression)
      .replacingOccurrences(of: #"<[^>]+>"#, with: "", options: .regularExpression)
      .replacingOccurrences(of: "&lt;", with: "<")
      .replacingOccurrences(of: "&gt;", with: ">")
      .replacingOccurrences(of: "&quot;", with: "\"")
      .replacingOccurrences(of: "&#39;", with: "'")
      .replacingOccurrences(of: "&amp;", with: "&")
  }
}
