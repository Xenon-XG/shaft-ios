import SwiftUI

struct RanksCover: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  let open: () -> Void

  var body: some View {
    Button(action: open) {
      VStack(alignment: .leading, spacing: 7) {
        Image(systemName: "trophy.fill")
          .font(.title3.weight(.semibold))
          .accessibilityHidden(true)
        Text("作品排行榜").font(.title.bold())
        HStack(spacing: 6) {
          Text("插画与漫画")
          Image(systemName: "arrow.right").accessibilityHidden(true)
        }
        .font(.subheadline.weight(.medium))
      }
      .padding(20)
      .frame(maxWidth: .infinity, minHeight: 136, alignment: .leading)
      .foregroundStyle(ShaftTheme.coverInk)
      .background {
        GeometryReader { proxy in
          let paper = ShaftTheme.cover
          ZStack(alignment: .trailing) {
            paper
            if !typeSize.isAccessibilitySize {
              Image("RankCover").resizable().scaledToFill()
                .frame(width: proxy.size.width * 0.70, height: proxy.size.height)
                .clipped()
              LinearGradient(
                stops: [.init(color: paper, location: 0.34), .init(color: paper.opacity(0.96), location: 0.42),
                        .init(color: paper.opacity(0.45), location: 0.57), .init(color: .clear, location: 0.77)],
                startPoint: .leading, endPoint: .trailing)
            }
          }
        }
      }
      .clipShape(RoundedRectangle(cornerRadius: 20))
    }
    .buttonStyle(.plain)
    .accessibilityLabel("打开作品排行榜")
    .accessibilityIdentifier("discover.rankings")
  }
}

struct BrowseShortcutLabel: View {
  @Environment(\.dynamicTypeSize) private var typeSize
  let title: String
  let symbol: String
  var selected = false

  var body: some View {
    Group {
      if typeSize.isAccessibilitySize {
        HStack(spacing: 12) {
          icon
          caption
          Spacer(minLength: 0)
        }
      } else {
        VStack(spacing: 6) {
          icon
          caption
        }
      }
    }
    .frame(maxWidth: .infinity, minHeight: 44)
    .padding(.vertical, 5)
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
  }

  private var icon: some View {
    Image(systemName: symbol)
      .font(.title3.weight(.semibold))
      .foregroundStyle(.tint)
      .frame(width: 42, height: 42)
      .background(.tint.opacity(selected ? 0.17 : 0.07), in: RoundedRectangle(cornerRadius: 14))
      .overlay {
        if selected { RoundedRectangle(cornerRadius: 14).strokeBorder(.tint, lineWidth: 1.5) }
      }
      .accessibilityHidden(true)
  }

  private var caption: some View {
    Text(title)
      .font(.subheadline.weight(selected ? .bold : .medium))
      .foregroundStyle(selected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
      .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .center)
      .fixedSize(horizontal: false, vertical: true)
  }
}

struct BrowseSectionTitle: View {
  let title: String

  var body: some View {
    Text(title).font(.title3.bold())
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityAddTraits(.isHeader)
  }
}

struct BrowseTile: View {
  let title: String
  let symbol: String
  var count: Int? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Image(systemName: symbol).font(.title3.weight(.medium)).foregroundStyle(.tint)
          .accessibilityHidden(true)
        Spacer()
        if let count {
          Text(count, format: .number).font(.subheadline.monospacedDigit())
            .foregroundStyle(ShaftTheme.muted)
        }
      }
      Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(14)
    .frame(maxWidth: .infinity, minHeight: 78, alignment: .leading)
    .background(ShaftTheme.placeholder, in: RoundedRectangle(cornerRadius: 15))
    .overlay { RoundedRectangle(cornerRadius: 15).strokeBorder(ShaftTheme.border).allowsHitTesting(false) }
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(title)
    .accessibilityValue(count.map { String($0) } ?? "")
  }
}

struct BrowseRow: View {
  let title: String
  let symbol: String
  var detail: String? = nil

  var body: some View {
    HStack(spacing: 12) {
      Image(systemName: symbol).font(.body.weight(.medium))
        .frame(width: 28).foregroundStyle(.tint).accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).font(.body.weight(.medium)).foregroundStyle(.primary)
        if let detail {
          Text(detail).font(.subheadline).foregroundStyle(ShaftTheme.muted)
        }
      }
      Spacer(minLength: 6)
      Image(systemName: "chevron.right").font(.caption.bold())
        .foregroundStyle(ShaftTheme.muted).accessibilityHidden(true)
    }
    .padding(.horizontal, 14).padding(.vertical, 8)
    .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
    .contentShape(Rectangle())
    .accessibilityElement(children: .combine)
  }
}

struct BrowseLinks<Content: View>: View {
  @ViewBuilder var content: () -> Content

  var body: some View {
    VStack(spacing: 0, content: content)
      .background(ShaftTheme.surface, in: RoundedRectangle(cornerRadius: 16))
      .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(ShaftTheme.border).allowsHitTesting(false) }
      .buttonStyle(.plain)
  }
}

struct BrowseSections<Selection: Hashable>: View {
  let title: String
  let values: [Selection]
  @Binding var selection: Selection
  let label: (Selection) -> String

  var body: some View {
    ViewThatFits(in: .horizontal) {
      tabs
      ScrollView(.horizontal) { tabs }.scrollIndicators(.hidden)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(title)
  }

  private var tabs: some View {
    HStack(spacing: 6) {
      ForEach(values, id: \.self) { value in
        Button {
          selection = value
        } label: {
          Text(label(value))
            .font(.subheadline.weight(value == selection ? .bold : .medium))
            .fixedSize()
            .padding(.horizontal, 9)
            .frame(minWidth: 44, minHeight: 44)
            .overlay(alignment: .bottom) {
              if value == selection {
                Capsule().fill(.tint).frame(width: 22, height: 3).accessibilityHidden(true)
              }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(value == selection ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
        .accessibilityAddTraits(value == selection ? [.isSelected] : [])
      }
    }
  }
}

struct PixivSignInAction: View {
  @Environment(SessionStore.self) private var session

  var body: some View {
    if session.signingIn {
      ProgressView("正在登录…")
    } else if session.user == nil, !session.accounts.isEmpty {
      NavigationLink { AccountsView() } label: {
        Label("选择已有账号", systemImage: "person.2.fill")
      }
      .buttonStyle(ShaftPrimaryButton())
    } else if session.canSignIn {
      Button("登录 Pixiv", systemImage: "person.crop.circle") { Task { await session.signIn() } }
        .buttonStyle(ShaftPrimaryButton())
    } else {
      NavigationLink { PixivLoginSettingsView() } label: { Label("配置 Pixiv 登录", systemImage: "key.fill") }
        .buttonStyle(ShaftPrimaryButton())
    }
    if let error = session.errorMessage { Text(error).font(.footnote).foregroundStyle(.secondary) }
  }
}
