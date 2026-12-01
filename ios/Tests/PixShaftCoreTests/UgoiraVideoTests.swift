#if canImport(AVFoundation)
  import AVFoundation
  import CoreGraphics
  import CoreVideo
  import Foundation
  import ImageIO
  import Testing
  import UniformTypeIdentifiers

  @testable import PixShaftCore

  @Test func mp4RetainsVariableFrameTimingAndTheLastFrameDuration() async throws {
    let url = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
    defer { try? FileManager.default.removeItem(at: url) }
    let first = try png(red: 1, blue: 0)
    let second = try png(red: 0, blue: 1)
    let frames = [
      UgoiraFrame(name: "0.png", duration: 0.115, data: first),
      UgoiraFrame(name: "1.png", duration: 0.285, data: second),
    ]
    try await UgoiraVideo.encode(frames, to: url)
    let asset = AVURLAsset(url: url)
    let duration = try await asset.load(.duration)
    let tracks = try await asset.loadTracks(withMediaType: .video)
    let track = try #require(tracks.first)
    let dimensions = try await track.load(.naturalSize)
    #expect(dimensions.width == 64)
    #expect(dimensions.height == 48)
    #expect(abs(duration.seconds - 0.4) < 0.02)

    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(
      track: track,
      outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
    try #require(reader.canAdd(output))
    reader.add(output)
    try #require(reader.startReading())
    var timestamps: [Double] = []
    while let sample = output.copyNextSampleBuffer() {
      timestamps.append(CMSampleBufferGetPresentationTimeStamp(sample).seconds)
    }
    #expect(reader.status == .completed)
    #expect(timestamps.count == 2, "Decoded sample times: \(timestamps)")
    let firstTime = try #require(timestamps.first)
    let lastTime = try #require(timestamps.last)
    #expect(abs(firstTime) < 0.002, "Decoded sample times: \(timestamps)")
    #expect(abs(lastTime - 0.115) < 0.002, "Decoded sample times: \(timestamps)")
  }

  private func png(red: CGFloat, blue: CGFloat) throws -> Data {
    let context = try #require(
      CGContext(
        data: nil, width: 63, height: 47, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(red: red, green: 0, blue: blue, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 63, height: 47))
    let image = try #require(context.makeImage())
    let data = NSMutableData()
    let writer = try #require(
      CGImageDestinationCreateWithData(
        data as CFMutableData, UTType.png.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(writer, image, nil)
    try #require(CGImageDestinationFinalize(writer))
    return data as Data
  }
#endif
