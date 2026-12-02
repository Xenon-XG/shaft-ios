import ImageIO
import PixShaftCore
import SwiftUI
import UIKit

struct PlazaStickerPicker: View {
  @Environment(\.dismiss) private var dismiss
  let selected: Set<ShaftPlazaReaction.Key>
  let onSelect: (ShaftPlazaReaction.Key) -> Void
  @State private var category = ShaftStickerCategory.static
  @State private var stickers: [ShaftSticker] = []
  @State private var visibleCategory: ShaftStickerCategory?
  @State private var error: String?
  @State private var attempt = 0

  private struct Request: Hashable {
    let category: ShaftStickerCategory
    let attempt: Int
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        Picker("贴纸分类", selection: $category) {
          Text("表情").tag(ShaftStickerCategory.static)
          Text("自定义").tag(ShaftStickerCategory.customized)
          Text("动图").tag(ShaftStickerCategory.animation)
        }
        .pickerStyle(.segmented)
        .padding()
        if let error {
          ShaftStatus(title: "无法加载贴纸", icon: "wifi.exclamationmark", message: error) {
            attempt += 1
          }
        } else if visibleCategory != category {
          ProgressView("正在加载贴纸…").padding()
        } else {
          ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 54), spacing: 8)], spacing: 9) {
              ForEach(stickers) { sticker in
                let key = ShaftPlazaReaction.Key.sticker(sticker.id)
                Button {
                  onSelect(key)
                  dismiss()
                } label: {
                  PlazaStickerIcon(id: sticker.id, sticker: sticker)
                    .frame(width: 38, height: 38)
                    .frame(minWidth: 48, minHeight: 48)
                    .background(selected.contains(key) ? ShaftTheme.placeholder : .clear, in: RoundedRectangle(cornerRadius: 10))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text(verbatim: sticker.name))
                .accessibilityAddTraits(selected.contains(key) ? .isSelected : [])
              }
            }
            .padding(.horizontal)
          }
        }
      }
      .frame(maxHeight: .infinity, alignment: .top)
      .navigationTitle("添加表情")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) { Button("关闭") { dismiss() } }
      }
    }
    .task(id: Request(category: category, attempt: attempt)) { await load(category) }
  }

  private func load(_ type: ShaftStickerCategory) async {
    error = nil
    visibleCategory = nil
    do {
      let result = try await ShaftStickers.shared.stickers(in: type)
      try Task.checkCancellation()
      guard category == type else { return }
      stickers = result
      visibleCategory = type
    } catch {
      if !Task.isCancelled, category == type { self.error = error.localizedDescription }
    }
  }
}

struct PlazaStickerIcon: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let id: Int64
  var sticker: ShaftSticker?
  var animated = false
  @State private var item: ShaftSticker?
  @State private var image: UIImage?

  var body: some View {
    Group {
      if let value = sticker ?? item, value.category == .static {
        Text(verbatim: value.name).font(.title3)
      } else if let image {
        StickerImage(image: image)
      } else if let value = sticker ?? item {
        Text(verbatim: value.name).font(.caption2).lineLimit(1).foregroundStyle(.secondary)
      } else {
        Image(systemName: "face.smiling").foregroundStyle(.secondary)
      }
    }
    .accessibilityHidden(true)
    .task(id: id) { await load() }
  }

  private func load() async {
    do {
      let value: ShaftSticker?
      if let sticker { value = sticker }
      else { value = try await ShaftStickers.shared.sticker(id) }
      try Task.checkCancellation()
      item = value
      guard let value, value.category != .static else { return }
      let bytes = try await ShaftStickers.shared.preview(value)
      try Task.checkCancellation()
      image = Self.preview(bytes, animate: animated && !reduceMotion && value.category == .animation)
    } catch {
      // A sticker remains selectable when the optional image is temporarily unavailable.
    }
  }

  private static func preview(_ data: Data, animate: Bool) -> UIImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = props[kCGImagePropertyPixelWidth] as? Int, (1...128).contains(width),
      let height = props[kCGImagePropertyPixelHeight] as? Int, (1...128).contains(height),
      let first = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    let thumbnail = UIImage(cgImage: first)
    let count = CGImageSourceGetCount(source)
    guard animate, (2...120).contains(count) else { return thumbnail }
    var frames = [thumbnail]
    for index in 1..<count {
      if let frame = CGImageSourceCreateImageAtIndex(source, index, nil) {
        frames.append(UIImage(cgImage: frame))
      }
    }
    return UIImage.animatedImage(with: frames, duration: Double(frames.count) * 0.083) ?? thumbnail
  }
}

private struct StickerImage: UIViewRepresentable {
  let image: UIImage

  func makeUIView(context: Context) -> UIImageView {
    let view = UIImageView()
    view.contentMode = .scaleAspectFit
    view.clipsToBounds = true
    view.setContentHuggingPriority(.defaultLow, for: .horizontal)
    view.setContentHuggingPriority(.defaultLow, for: .vertical)
    return view
  }

  func updateUIView(_ view: UIImageView, context: Context) {
    if view.image !== image { view.image = image }
  }
}
