#if canImport(CoreML)
  import CoreGraphics
  import CoreML
  import Foundation
  import Testing

  @testable import PixShaftCore

  @Test func realESRGANModelProducesLargerPixelsAndKeepsAlpha() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent()
    let model = root.appending(path: "App/Models/RealESRGAN2x.mlmodel")
    let compiled = try MLModel.compileModel(at: model)
    defer { try? FileManager.default.removeItem(at: compiled) }

    let context = try #require(
      CGContext(
        data: nil, width: 6, height: 4, bitsPerComponent: 8, bytesPerRow: 24,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.clear(CGRect(x: 0, y: 0, width: 6, height: 4))
    context.setFillColor(red: 0.8, green: 0.2, blue: 0.4, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 4, height: 4))
    let original = try #require(context.makeImage())
    var progress: [Double] = []
    let result = try ImageUpscaler.upscale(
      original, modelURL: compiled, factor: 2, computeUnits: .cpuOnly
    ) { progress.append($0) }
    #expect(result.width == 12)
    #expect(result.height == 8)
    let data = try #require(result.dataProvider?.data)
    let pixel = try #require(CFDataGetBytePtr(data))
    #expect(pixel[0] > pixel[1])
    #expect(pixel[3] == 255)
    #expect(pixel[(result.width - 1) * 4 + 3] == 0)
    #expect(progress.last == 1)
  }
#endif
