import Foundation

enum UgoiraFrameTiming {
  static func intervals(milliseconds: Int, factor: Int) -> [Int] {
    let pieces = min(max(factor, 1), max(1, milliseconds / 20))
    return (0..<pieces).map { index in
      milliseconds * (index + 1) / pieces - milliseconds * index / pieces
    }
  }
}

#if canImport(Vision)
  import CoreGraphics
  import CoreVideo
  import ImageIO
  import UniformTypeIdentifiers
  import Vision

  public enum UgoiraInterpolation {
    private static let maxImageBytes = 96 * 1024 * 1024

    public static func interpolate(
      _ animation: UgoiraAnimation, factor: Int, progress: (Double) -> Void = { _ in }
    ) throws -> UgoiraAnimation {
      guard factor == 2 || factor == 4, animation.frames.count > 1 else { return animation }
      let plans = animation.frames.map {
        UgoiraFrameTiming.intervals(
          milliseconds: Int(($0.duration * 1_000).rounded()), factor: factor)
      }
      guard plans.contains(where: { $0.count > 1 }) else { return animation }

      var frames: [UgoiraFrame] = []
      var bytes = 0
      let count = animation.frames.count
      for index in 0..<count {
        try Task.checkCancellation()
        let frame = animation.frames[index]
        let delays = plans[index]
        frames.append(
          UgoiraFrame(
            name: frame.name, duration: Double(delays[0]) / 1_000, data: frame.data))
        if delays.count > 1 {
          let next = animation.frames[(index + 1) % count]
          let intermediate = try autoreleasepool {
            try synthesize(from: frame, to: next, delays: Array(delays.dropFirst()), index: index)
          }
          bytes += intermediate.reduce(0) { $0 + $1.data.count }
          guard bytes <= maxImageBytes, frames.count + intermediate.count <= 6_000
          else { throw UgoiraError.tooLarge }
          frames.append(contentsOf: intermediate)
        }
        progress(Double(index + 1) / Double(count))
      }
      return UgoiraAnimation(frames: frames)
    }

    private static func synthesize(
      from frame: UgoiraFrame, to next: UgoiraFrame, delays: [Int], index: Int
    ) throws -> [UgoiraFrame] {
      let start = try decode(frame)
      let end = try decode(next)
      guard start.width == end.width, start.height == end.height
      else { throw InterpolationError.frameSizeMismatch }
      let forward = try flow(from: start, to: end)
      try Task.checkCancellation()
      let backward = try flow(from: end, to: start)
      let left = try Pixels(image: start)
      let right = try Pixels(image: end)
      return try delays.enumerated().map { interval, delay in
        try Task.checkCancellation()
        let fraction = Float(interval + 1) / Float(delays.count + 1)
        let pixels = try blend(
          left, right, forward: forward, backward: backward, fraction: fraction)
        let data = try pixels.png()
        return UgoiraFrame(
          name: "motion-\(index)-\(interval + 1).png",
          duration: Double(delay) / 1_000, data: data)
      }
    }

    private static func decode(_ frame: UgoiraFrame) throws -> CGImage {
      guard let source = CGImageSourceCreateWithData(frame.data as CFData, nil),
        let image = CGImageSourceCreateThumbnailAtIndex(
          source, 0,
          [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 720,
          ] as CFDictionary)
      else { throw UgoiraError.invalidArchive }
      return image
    }

    private static func flow(from first: CGImage, to second: CGImage) throws -> CVPixelBuffer {
      let request = VNGenerateOpticalFlowRequest(targetedCGImage: first, options: [:])
      request.computationAccuracy = .medium
      request.outputPixelFormat = kCVPixelFormatType_TwoComponent32Float
      try VNImageRequestHandler(cgImage: second, options: [:]).perform([request])
      guard let observation = request.results?.first else { throw InterpolationError.noVectors }
      return observation.pixelBuffer
    }

    private static func blend(
      _ left: Pixels, _ right: Pixels, forward: CVPixelBuffer, backward: CVPixelBuffer,
      fraction: Float
    ) throws -> Pixels {
      let width = left.width
      let height = left.height
      let flags = CVPixelBufferLockFlags.readOnly
      guard CVPixelBufferLockBaseAddress(forward, flags) == kCVReturnSuccess else {
        throw InterpolationError.noVectors
      }
      defer { CVPixelBufferUnlockBaseAddress(forward, flags) }
      guard CVPixelBufferLockBaseAddress(backward, flags) == kCVReturnSuccess else {
        throw InterpolationError.noVectors
      }
      defer { CVPixelBufferUnlockBaseAddress(backward, flags) }
      guard CVPixelBufferGetWidth(forward) == width, CVPixelBufferGetWidth(backward) == width,
        CVPixelBufferGetHeight(forward) == height, CVPixelBufferGetHeight(backward) == height,
        CVPixelBufferGetPixelFormatType(forward) == kCVPixelFormatType_TwoComponent32Float,
        CVPixelBufferGetPixelFormatType(backward) == kCVPixelFormatType_TwoComponent32Float,
        let forward = MotionField(forward), let backward = MotionField(backward)
      else { throw InterpolationError.noVectors }
      var result = Pixels(width: width, height: height)
      let remaining = 1 - fraction
      for y in 0..<height {
        try Task.checkCancellation()
        for x in 0..<width {
          let motionA = forward.vector(x: x, y: y)
          let motionB = backward.vector(x: x, y: y)
          let sampleA = left.sample(
            x: Float(x) - motionA.x * fraction, y: Float(y) - motionA.y * fraction)
          let sampleB = right.sample(
            x: Float(x) - motionB.x * remaining, y: Float(y) - motionB.y * remaining)
          let mix = sampleA * remaining + sampleB * fraction
          let pixel = (y * width + x) * 4
          for channel in 0..<4 {
            result.bytes[pixel + channel] = UInt8(clamping: Int(mix[channel].rounded()))
          }
        }
      }
      return result
    }

    private struct MotionField {
      let samples: UnsafePointer<Float>
      let rowStride: Int

      init?(_ buffer: CVPixelBuffer) {
        guard let address = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        samples = UnsafePointer(address.assumingMemoryBound(to: Float.self))
        rowStride = CVPixelBufferGetBytesPerRow(buffer) / MemoryLayout<Float>.stride
      }

      func vector(x: Int, y: Int) -> SIMD2<Float> {
        let offset = y * rowStride + x * 2
        let horizontal = samples[offset]
        let vertical = samples[offset + 1]
        return SIMD2(horizontal.isFinite ? horizontal : 0, vertical.isFinite ? vertical : 0)
      }
    }

    private struct Pixels {
      let width: Int
      let height: Int
      var bytes: [UInt8]

      private static var bitmap: CGBitmapInfo {
        CGBitmapInfo(
          rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.byteOrder32Big.rawValue)
      }

      init(width: Int, height: Int) {
        self.width = width
        self.height = height
        bytes = [UInt8](repeating: 0, count: width * height * 4)
      }

      init(image: CGImage) throws {
        self.init(width: image.width, height: image.height)
        let width = width
        let height = height
        try bytes.withUnsafeMutableBytes { buffer in
          guard
            let context = CGContext(
              data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
              bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
              bitmapInfo: Self.bitmap.rawValue)
          else { throw UgoiraError.invalidArchive }
          context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        }
      }

      func sample(x: Float, y: Float) -> SIMD4<Float> {
        let x = min(max(x, 0), Float(width - 1))
        let y = min(max(y, 0), Float(height - 1))
        let x0 = Int(x)
        let y0 = Int(y)
        let x1 = min(x0 + 1, width - 1)
        let y1 = min(y0 + 1, height - 1)
        let dx = x - Float(x0)
        let dy = y - Float(y0)
        let first = pixel(x0, y0) * (1 - dx) + pixel(x1, y0) * dx
        let second = pixel(x0, y1) * (1 - dx) + pixel(x1, y1) * dx
        return first * (1 - dy) + second * dy
      }

      private func pixel(_ x: Int, _ y: Int) -> SIMD4<Float> {
        let offset = (y * width + x) * 4
        return SIMD4(
          Float(bytes[offset]), Float(bytes[offset + 1]), Float(bytes[offset + 2]),
          Float(bytes[offset + 3]))
      }

      func png() throws -> Data {
        let data = NSMutableData()
        guard let provider = CGDataProvider(data: Data(bytes) as CFData),
          let image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: Self.bitmap,
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent),
          let writer = CGImageDestinationCreateWithData(
            data as CFMutableData, UTType.png.identifier as CFString, 1, nil)
        else { throw UgoiraError.invalidArchive }
        CGImageDestinationAddImage(writer, image, nil)
        guard CGImageDestinationFinalize(writer) else { throw UgoiraError.invalidArchive }
        return data as Data
      }
    }

    private enum InterpolationError: LocalizedError {
      case frameSizeMismatch
      case noVectors

      var errorDescription: String? {
        switch self {
        case .frameSizeMismatch: "动图帧尺寸不同，无法使用光流补帧。"
        case .noVectors: "设备未能生成动图所需的运动向量。"
        }
      }
    }
  }
#endif
