import Foundation
import PixShaftZlib

enum GzipBackup {
  static let maximumSize = 128 * 1024 * 1024

  static func encode(_ data: Data) throws -> Data {
    try transform(data, compressing: true)
  }

  static func decode(_ data: Data) throws -> Data {
    try transform(data, compressing: false)
  }

  private static func transform(_ data: Data, compressing: Bool) throws -> Data {
    guard data.count <= maximumSize else { throw ShaftBackupError.tooLarge }
    var stream = z_stream()
    let windowBits = MAX_WBITS + 16
    let streamSize = Int32(MemoryLayout<z_stream>.size)
    let initialized = compressing
      ? deflateInit2_(
        &stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, windowBits, 8, Z_DEFAULT_STRATEGY,
        ZLIB_VERSION, streamSize)
      : inflateInit2_(&stream, windowBits, ZLIB_VERSION, streamSize)
    guard initialized == Z_OK else { throw ShaftBackupError.invalidBackup }
    defer { _ = compressing ? deflateEnd(&stream) : inflateEnd(&stream) }

    var output = Data()
    let chunkSize = 64 * 1024
    var chunk = [UInt8](repeating: 0, count: chunkSize)
    try data.withUnsafeBytes { (input: UnsafeRawBufferPointer) in
      stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
      stream.avail_in = UInt32(input.count)
      while true {
        try Task.checkCancellation()
        let status = chunk.withUnsafeMutableBufferPointer { buffer in
          stream.next_out = buffer.baseAddress
          stream.avail_out = UInt32(chunkSize)
          return compressing ? deflate(&stream, Z_FINISH) : inflate(&stream, Z_NO_FLUSH)
        }
        let written = chunkSize - Int(stream.avail_out)
        guard output.count <= maximumSize - written else { throw ShaftBackupError.tooLarge }
        output.append(contentsOf: chunk.prefix(written))
        if status == Z_STREAM_END {
          guard stream.avail_in == 0 else { throw ShaftBackupError.invalidBackup }
          return
        }
        guard status == Z_OK, written > 0 else { throw ShaftBackupError.invalidBackup }
      }
    }
    return output
  }
}
