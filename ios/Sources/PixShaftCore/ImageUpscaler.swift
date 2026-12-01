#if canImport(CoreML)
  import CoreGraphics
  import CoreML
  import Foundation

  public enum ImageUpscaler {
    private static let tileSize = 128
    private static let margin = 20
    private static let stride = tileSize - 2 * margin
    private static var colorSpace: CGColorSpace {
      CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    }
    private static let bitmap =
      CGImageAlphaInfo.premultipliedLast.rawValue
      | CGBitmapInfo.byteOrder32Big.rawValue

    public static func upscale(
      _ source: CGImage, modelURL: URL, factor: Int,
      computeUnits: MLComputeUnits = .all, progress: (Double) -> Void = { _ in }
    ) throws -> CGImage {
      guard factor == 2 || factor == 4 else { throw UpscaleError.invalidImage }
      let bound = 3_072 / factor
      guard source.width <= bound, source.height <= bound else { throw UpscaleError.imageTooLarge }
      try Task.checkCancellation()
      let config = MLModelConfiguration()
      config.computeUnits = computeUnits
      let model = try MLModel(contentsOf: modelURL, configuration: config)
      let stages = factor == 2 ? 1 : 2
      var image = try Bitmap(cgImage: source)
      let total =
        tileCount(width: image.width, height: image.height)
        + (stages == 2 ? tileCount(width: image.width * 2, height: image.height * 2) : 0)
      var completed = 0
      for _ in 0..<stages {
        image = try expand(image, model: model) {
          completed += 1
          progress(Double(completed) / Double(total))
        }
      }
      return try image.cgImage()
    }

    private static func tileCount(width: Int, height: Int) -> Int {
      ((width + stride - 1) / stride) * ((height + stride - 1) / stride)
    }

    private static func expand(_ input: Bitmap, model: MLModel, didFinishTile: () -> Void)
      throws -> Bitmap
    {
      let size = tileSize
      let inputArray = try MLMultiArray(
        shape: [1, 3, NSNumber(value: size), NSNumber(value: size)], dataType: .float32)
      let features = try MLDictionaryFeatureProvider(dictionary: ["data": inputArray])
      var result = Bitmap(width: input.width * 2, height: input.height * 2)
      for y in Swift.stride(from: 0, to: input.height, by: stride) {
        for x in Swift.stride(from: 0, to: input.width, by: stride) {
          try Task.checkCancellation()
          try autoreleasepool {
            fill(inputArray, from: input, x: x, y: y)
            let prediction = try model.prediction(from: features)
            guard let values = prediction.featureValue(for: "output")?.multiArrayValue,
              values.dataType == .float32,
              values.shape.map(\.intValue) == [1, 3, size * 2, size * 2]
            else { throw UpscaleError.invalidPrediction }
            stitch(
              values, into: &result, source: input, x: x, y: y,
              columns: min(stride, input.width - x), rows: min(stride, input.height - y))
          }
          didFinishTile()
        }
      }
      return result
    }

    private static func fill(_ array: MLMultiArray, from bitmap: Bitmap, x: Int, y: Int) {
      let stride = array.strides.map(\.intValue)
      let values = array.dataPointer.assumingMemoryBound(to: Float.self)
      for row in 0..<tileSize {
        let inputRow = min(max(0, y + row - margin), bitmap.height - 1)
        for col in 0..<tileSize {
          let inputCol = min(max(0, x + col - margin), bitmap.width - 1)
          let pixel = (inputRow * bitmap.width + inputCol) * 4
          let inputIndex = row * stride[2] + col * stride[3]
          let alpha = Float(bitmap.bytes[pixel + 3])
          let reciprocal = alpha > 0 ? 1 / alpha : 0
          for channel in 0..<3 {
            values[inputIndex + channel * stride[1]] =
              Float(bitmap.bytes[pixel + channel]) * reciprocal
          }
        }
      }
    }

    private static func stitch(
      _ array: MLMultiArray, into output: inout Bitmap, source: Bitmap, x: Int, y: Int,
      columns: Int, rows: Int
    ) {
      let stride = array.strides.map(\.intValue)
      let values = array.dataPointer.assumingMemoryBound(to: Float.self)
      let halo = margin * 2
      for row in 0..<(rows * 2) {
        for col in 0..<(columns * 2) {
          let original = (((y + row / 2) * source.width) + x + col / 2) * 4
          let pixel = (((y * 2 + row) * output.width) + x * 2 + col) * 4
          let sample = (row + halo) * stride[2] + (col + halo) * stride[3]
          let alpha = source.bytes[original + 3]
          for channel in 0..<3 {
            let value = values[sample + channel * stride[1]]
            let color = value.isFinite ? min(max(0, value), 1) : 0
            output.bytes[pixel + channel] = UInt8((color * Float(alpha)).rounded())
          }
          output.bytes[pixel + 3] = alpha
        }
      }
    }

    private struct Bitmap {
      let width: Int
      let height: Int
      var bytes: [UInt8]

      init(width: Int, height: Int) {
        self.width = width
        self.height = height
        bytes = [UInt8](repeating: 0, count: width * height * 4)
      }

      init(cgImage: CGImage) throws {
        self.init(width: cgImage.width, height: cgImage.height)
        let width = width
        let height = height
        try bytes.withUnsafeMutableBytes { buffer in
          guard
            let context = CGContext(
              data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
              bytesPerRow: width * 4, space: colorSpace, bitmapInfo: bitmap)
          else { throw UpscaleError.invalidImage }
          context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
      }

      func cgImage() throws -> CGImage {
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
          let image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: colorSpace, bitmapInfo: CGBitmapInfo(rawValue: bitmap),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        else { throw UpscaleError.invalidImage }
        return image
      }
    }

    private enum UpscaleError: LocalizedError {
      case invalidImage
      case invalidPrediction
      case imageTooLarge

      var errorDescription: String? {
        switch self {
        case .invalidImage: "无法读取要放大的图片。"
        case .invalidPrediction: "超分辨率模型返回了无效图片。"
        case .imageTooLarge: "图片超出了此放大倍率支持的尺寸。"
        }
      }
    }
  }
#endif
