import SwiftUI

extension ShaftTheme {
  static func title(_ size: CGFloat, relativeTo style: Font.TextStyle) -> Font {
    .custom("Montserrat-SemiBold", size: size, relativeTo: style)
  }

  static func body(_ size: CGFloat, relativeTo style: Font.TextStyle) -> Font {
    .custom("Montserrat-Regular", size: size, relativeTo: style)
  }
}

struct ShaftPrimaryButton: ButtonStyle {
  @Environment(AppPreferences.self) private var preferences
  @Environment(\.colorScheme) private var scheme
  @Environment(\.isEnabled) private var isEnabled

  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .font(.headline)
      .multilineTextAlignment(.center)
      .padding(.horizontal, 20)
      .padding(.vertical, 10)
      .frame(minHeight: 48)
      .foregroundStyle(isEnabled ? preferences.accent.foreground(in: scheme) : ShaftTheme.muted)
      .background(isEnabled ? preferences.accent.color(in: scheme) : ShaftTheme.placeholder, in: Capsule())
      .opacity(configuration.isPressed ? 0.85 : 1)
  }
}

struct ShaftActionBar<Content: View>: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  @ViewBuilder let content: () -> Content

  var body: some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
      : AnyLayout(HStackLayout(spacing: 4))
    layout { content() }
      .buttonStyle(.plain)
      .padding(4)
      .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 16))
  }
}

struct ShaftActionLabel: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  let title: String
  let symbol: String

  init(_ title: String, symbol: String) {
    self.title = title
    self.symbol = symbol
  }

  var body: some View {
    let layout = typeSize.isAccessibilitySize
      ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(spacing: 5))
    layout {
      Image(systemName: symbol).font(.title3.weight(.medium)).foregroundStyle(.tint)
        .accessibilityHidden(true)
      Text(title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
    }
    .padding(.horizontal, 4).padding(.vertical, 6)
    .frame(maxWidth: .infinity, minHeight: 48, alignment: typeSize.isAccessibilitySize ? .leading : .center)
    .contentShape(Rectangle())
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
        Button("重试", systemImage: "arrow.clockwise", action: retry)
          .buttonStyle(ShaftPrimaryButton())
      }
    }
    .padding(24)
    .frame(maxWidth: .infinity)
  }
}

struct ShaftSignInPrompt: View {
  let title: String
  let icon: String

  var body: some View {
    ContentUnavailableView {
      Label {
        Text(title).font(.title3.weight(.semibold))
      } icon: {
        Image(systemName: icon).foregroundStyle(.tint)
      }
    } actions: {
      PixivSignInAction()
    }
  }
}
