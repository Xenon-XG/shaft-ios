#if canImport(AVFoundation)
  import AVFoundation
  import CoreGraphics
  import CoreMedia
  import CoreVideo
  import Foundation
  import ImageIO

  public enum UgoiraVideo {
    private static let timeScale: CMTimeScale = 1_000
    private static let maxPixels = 1_920

    public static func encode(_ frames: [UgoiraFrame], to destination: URL) async throws {
      guard let frame = frames.first, let firstImage = image(for: frame) else {
        throw EncodingError.invalidFrame
      }
      let width = max(16, (firstImage.width + 1) & ~1)
      let height = max(16, (firstImage.height + 1) & ~1)
      let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
      writer.movieTimeScale = timeScale
      writer.shouldOptimizeForNetworkUse = true
      let input = AVAssetWriterInput(
        mediaType: .video,
        outputSettings: [
          AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
          AVVideoCompressionPropertiesKey: [
            AVVideoAllowFrameReorderingKey: false,
            AVVideoAverageBitRateKey: max(250_000, min(12_000_000, width * height * 5)),
          ],
        ])
      input.mediaTimeScale = timeScale
      guard writer.canAdd(input) else { throw EncodingError.unavailable }
      writer.add(input)
      guard writer.startWriting() else { throw writer.error ?? EncodingError.unavailable }
      writer.startSession(atSourceTime: .zero)

      do {
        let buffers = try bufferPool(width: width, height: height)
        var timestamp = CMTime.zero
        for (index, frame) in frames.enumerated() {
          try Task.checkCancellation()
          try await waitForInput(input, writer: writer)
          let duration = CMTime(seconds: frame.duration, preferredTimescale: timeScale)
          guard duration.isNumeric, duration.value > 0 else { throw EncodingError.invalidFrame }
          try autoreleasepool {
            guard let decoded = index == 0 ? firstImage : image(for: frame) else {
              throw EncodingError.invalidFrame
            }
            let buffer = try pixels(decoded, pool: buffers, width: width, height: height)
            let sample = try timedSample(buffer, timestamp: timestamp, duration: duration)
            guard input.append(sample) else { throw writer.error ?? EncodingError.unavailable }
          }
          timestamp = CMTimeAdd(timestamp, duration)
        }
        writer.endSession(atSourceTime: timestamp)
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? EncodingError.unavailable }
        try Task.checkCancellation()
      } catch {
        if writer.status == .writing { writer.cancelWriting() }
        try? FileManager.default.removeItem(at: destination)
        throw error
      }
    }

    private static func waitForInput(_ input: AVAssetWriterInput, writer: AVAssetWriter)
      async throws
    {
      let deadline = ContinuousClock.now + .seconds(20)
      while !input.isReadyForMoreMediaData {
        guard writer.status == .writing, ContinuousClock.now < deadline else {
          throw writer.error ?? EncodingError.unavailable
        }
        try await Task.sleep(for: .milliseconds(10))
      }
    }

    private static func image(for frame: UgoiraFrame) -> CGImage? {
      guard let source = CGImageSourceCreateWithData(frame.data as CFData, nil) else { return nil }
      return CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceCreateThumbnailWithTransform: true,
          kCGImageSourceThumbnailMaxPixelSize: maxPixels,
          kCGImageSourceShouldCacheImmediately: true,
        ] as CFDictionary)
    }

    private static func bufferPool(width: Int, height: Int) throws -> CVPixelBufferPool {
      var pool: CVPixelBufferPool?
      let attributes =
        [
          kCVPixelBufferWidthKey: width,
          kCVPixelBufferHeightKey: height,
          kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
          kCVPixelBufferCGImageCompatibilityKey: true,
          kCVPixelBufferCGBitmapContextCompatibilityKey: true,
          kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: String],
        ] as CFDictionary
      guard CVPixelBufferPoolCreate(nil, nil, attributes, &pool) == kCVReturnSuccess, let pool
      else {
        throw EncodingError.unavailable
      }
      return pool
    }

    private static func pixels(
      _ image: CGImage, pool: CVPixelBufferPool, width: Int, height: Int
    ) throws -> CVPixelBuffer {
      var pixelBuffer: CVPixelBuffer?
      guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pixelBuffer) == kCVReturnSuccess,
        let pixelBuffer, CVPixelBufferLockBaseAddress(pixelBuffer, []) == kCVReturnSuccess
      else { throw EncodingError.unavailable }
      defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

      guard let address = CVPixelBufferGetBaseAddress(pixelBuffer),
        let context = CGContext(
          data: address, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: CVPixelBufferGetBytesPerRow(pixelBuffer),
          space: CGColorSpaceCreateDeviceRGB(),
          bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
            | CGImageAlphaInfo.premultipliedFirst.rawValue)
      else { throw EncodingError.unavailable }
      let canvas = CGRect(x: 0, y: 0, width: width, height: height)
      let content = AVMakeRect(
        aspectRatio: CGSize(width: image.width, height: image.height), insideRect: canvas)
      context.setFillColor(red: 0, green: 0, blue: 0, alpha: 1)
      context.fill(canvas)
      context.interpolationQuality = .high
      context.draw(image, in: content)
      return pixelBuffer
    }

    private static func timedSample(
      _ pixels: CVPixelBuffer, timestamp: CMTime, duration: CMTime
    ) throws -> CMSampleBuffer {
      var description: CMVideoFormatDescription?
      let descriptionResult = CMVideoFormatDescriptionCreateForImageBuffer(
        allocator: nil, imageBuffer: pixels, formatDescriptionOut: &description)
      guard descriptionResult == 0, let description else { throw EncodingError.unavailable }

      var timing = CMSampleTimingInfo(
        duration: duration, presentationTimeStamp: timestamp, decodeTimeStamp: .invalid)
      var sample: CMSampleBuffer?
      let sampleResult = CMSampleBufferCreateReadyWithImageBuffer(
        allocator: nil, imageBuffer: pixels, formatDescription: description,
        sampleTiming: &timing, sampleBufferOut: &sample)
      guard sampleResult == 0, let sample else { throw EncodingError.unavailable }
      return sample
    }

    private enum EncodingError: LocalizedError {
      case invalidFrame
      case unavailable

      var errorDescription: String? {
        switch self {
        case .invalidFrame: "无法读取要导出的动图帧。"
        case .unavailable: "此设备暂时无法将动图编码为 MP4。"
        }
      }
    }
  }
#endif
