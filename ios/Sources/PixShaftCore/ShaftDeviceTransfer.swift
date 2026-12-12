import Foundation

public struct ShaftTransferCode: Sendable, Equatable {
  public let address: String
  public let port: UInt16
  public let fingerprint: Data
  let nonce: Data

  public init?(rawValue: String) {
    guard rawValue.utf8.count <= 160 else { return nil }
    let fields = rawValue.split(separator: "/", omittingEmptySubsequences: false)
    guard fields.count == 5, fields[0] == "shaft-transfer:2",
      let port = UInt16(fields[2]), port > 0, fields[2] == String(port),
      let fingerprint = Self.bytes(fields[3], length: 32),
      let nonce = Self.bytes(fields[4], length: 16)
    else { return nil }
    let octets = fields[1].split(separator: ".", omittingEmptySubsequences: false)
    guard octets.count == 4,
      octets.allSatisfy({ part in UInt8(part).map { String($0) == part } ?? false }),
      let first = UInt8(octets[0]), first > 0, first != 127, first < 224
    else { return nil }
    self.address = String(fields[1])
    self.port = port
    self.fingerprint = fingerprint
    self.nonce = nonce
  }

  private static func bytes(_ field: Substring, length: Int) -> Data? {
    let encoded = field.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
    let padding = String(repeating: "=", count: (4 - encoded.utf8.count % 4) % 4)
    guard let data = Data(base64Encoded: encoded + padding), data.count == length,
      data.base64EncodedString() == encoded + padding else { return nil }
    return data
  }
}

public protocol ShaftTransferTransport: Sendable {
  func connect() async throws
  func read(count: Int) async throws -> Data
  func write(_ data: Data) async throws
  func close()
}

public enum ShaftTransferProgress: Equatable, Sendable {
  case connecting, waiting(String), preparing, receiving(Int), applying
}

public enum ShaftTransferError: LocalizedError, Equatable {
  case differentAccount, invalidResponse, timeout, interrupted
  public var errorDescription: String? {
    switch self {
    case .differentAccount: "请在两台设备上登录同一个 Pixiv 账号，再重新扫码。"
    case .invalidResponse: "换机数据不完整，请在旧设备上重新生成二维码。"
    case .timeout: "等待超时，请保持两台设备在同一 Wi-Fi 下，重新扫码。"
    case .interrupted: "传输已中断。请在旧设备上重新生成二维码。"
    }
  }
}

public struct ShaftTransferReceiver: Sendable {
  private let transport: any ShaftTransferTransport

  public init(transport: any ShaftTransferTransport) {
    self.transport = transport
  }

  // Wire values used by Android's DeviceTransfer. All integers are big endian.
  private enum Flag: UInt8 {
    case ready = 1, approved = 2, restored = 3, mismatch = 4, failed = 5, accepted = 6, apply = 7
  }

  public func receive(
    code: ShaftTransferCode, owner: Int64,
    progress: @MainActor @Sendable (ShaftTransferProgress) -> Void,
    restore: @MainActor @Sendable (ShaftBackup) async throws -> Void
  ) async throws {
    guard owner > 0 else { throw ShaftTransferError.differentAccount }
    defer { transport.close() }
    let payload = try await withTaskCancellationHandler {
      try await download(code: code, owner: owner, progress: progress)
    } onCancel: {
      transport.close()
    }
    do {
      try Task.checkCancellation()
      await progress(.applying)
      let archive = try decode(payload)
      try Task.checkCancellation()
      try await restore(archive)
    } catch {
      try? await send(.failed)
      throw error
    }
    // A lost final acknowledgement cannot undo an already committed local merge.
    try? await send(.restored)
  }

  private func download(
    code: ShaftTransferCode, owner: Int64,
    progress: @MainActor @Sendable (ShaftTransferProgress) -> Void
  ) async throws -> Data {
    await progress(.connecting)
    try await timed(seconds: 10) { try await transport.connect() }
    var claim = code.nonce
    withUnsafeBytes(of: owner.bigEndian) { claim.append(contentsOf: $0) }
    try await write(claim)
    let ready = try await read(count: 1)
    if ready.first == Flag.mismatch.rawValue { throw ShaftTransferError.differentAccount }
    guard ready.first == Flag.ready.rawValue else { throw ShaftTransferError.invalidResponse }
    let comparison = try await number(bytes: 4)
    guard comparison < 1_000_000 else { throw ShaftTransferError.invalidResponse }
    await progress(.waiting(String(format: "%06d", Int(comparison))))
    guard try await read(count: 1, timeout: 150).first == Flag.approved.rawValue else {
      throw ShaftTransferError.interrupted
    }
    try await send(.accepted)
    await progress(.preparing)
    let size = try await number(bytes: 8, timeout: 900)
    guard size > 0 else { throw ShaftTransferError.invalidResponse }
    guard size <= GzipBackup.maximumSize else { throw ShaftBackupError.tooLarge }
    var data = Data()
    var lastPercent = -1
    let deadline = ContinuousClock.now + .seconds(900)
    while data.count < Int(size) {
      guard ContinuousClock.now < deadline else { throw ShaftTransferError.timeout }
      let bytes = try await read(count: min(64 * 1024, Int(size) - data.count))
      data.append(bytes)
      let percent = data.count * 100 / Int(size)
      if lastPercent != percent {
        await progress(.receiving(percent))
        lastPercent = percent
      }
    }
    guard try await read(count: 1).first == Flag.apply.rawValue else {
      throw ShaftTransferError.interrupted
    }
    return data
  }

  private func decode(_ payload: Data) throws -> ShaftBackup {
    struct Header: Decodable {
      struct Fields: Decodable {
        init(from decoder: any Decoder) throws {
          _ = try decoder.container(keyedBy: CodingKeys.self)
        }
        private enum CodingKeys: CodingKey {}
      }
      let transferRecords: Fields
      let settings: Fields
      let pixShaftVersion: Int?
    }
    let data = try GzipBackup.decode(payload)
    guard let header = try? JSONDecoder().decode(Header.self, from: data), header.pixShaftVersion == nil else {
      throw ShaftTransferError.invalidResponse
    }
    return try ShaftBackup.read(data)
  }

  private func send(_ flag: Flag) async throws {
    try await write(Data([flag.rawValue]))
  }

  private func write(_ data: Data) async throws {
    try await timed(seconds: 30) { try await transport.write(data) }
  }

  private func read(count: Int, timeout: Int = 30) async throws -> Data {
    let data = try await timed(seconds: timeout) { try await transport.read(count: count) }
    guard data.count == count else { throw ShaftTransferError.interrupted }
    return data
  }

  private func number(bytes: Int, timeout: Int = 30) async throws -> UInt64 {
    let data = try await read(count: bytes, timeout: timeout)
    return data.reduce(0) { ($0 << 8) | UInt64($1) }
  }

  private func timed<Value: Sendable>(
    seconds: Int, operation: @Sendable @escaping () async throws -> Value
  ) async throws -> Value {
    try Task.checkCancellation()
    return try await withThrowingTaskGroup(of: Value.self) { group in
      group.addTask(operation: operation)
      group.addTask {
        try await Task.sleep(for: .seconds(seconds))
        throw ShaftTransferError.timeout
      }
      defer { group.cancelAll() }
      do {
        guard let result = try await group.next() else { throw ShaftTransferError.interrupted }
        return result
      } catch {
        // Finish the outstanding read before the group joins its children.
        transport.close()
        throw error
      }
    }
  }
}
