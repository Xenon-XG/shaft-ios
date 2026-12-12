#if canImport(Network) && canImport(Security) && canImport(CryptoKit) && canImport(Darwin)
import CryptoKit
import Darwin
import Foundation
import Network
import Security
import os

/// A single paired connection. Each transfer code authenticates an ephemeral self-signed certificate.
public final class ShaftTransferConnection: ShaftTransferTransport {
  private enum Failure: LocalizedError {
    case wifi, permission, certificate

    var errorDescription: String? {
      switch self {
      case .wifi: "请将两台设备连接到同一 Wi-Fi，并保持旧设备停留在换机页面。"
      case .permission: "请在系统设置中允许 PixShaft 访问本地网络，再重新扫码。"
      case .certificate: "旧设备的证书与二维码不符，请重新扫码。"
      }
    }
  }

  private struct State: Sendable {
    var closed = false
    var certificateVerified = false
    var monitor: NWPathMonitor?
    var connection: NWConnection?
    var connecting: CheckedContinuation<Void, Error>?
    var reader: CheckedContinuation<Data, Error>?
    var writer: CheckedContinuation<Void, Error>?
    var buffer = Data()
  }

  private let queue = DispatchQueue(label: "org.pixshaft.ios.transfer")
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let peer: IPv4Address
  private let port: NWEndpoint.Port
  private let fingerprint: Data

  public init(address: String, port: UInt16, fingerprint: Data) throws {
    guard let peer = IPv4Address(address), peer.interface == nil,
      !peer.isLoopback, !peer.isMulticast, peer != .any, peer != .broadcast,
      port > 0, let endpointPort = NWEndpoint.Port(rawValue: port), fingerprint.count == 32
    else { throw ShaftTransferError.invalidResponse }
    self.peer = peer
    self.port = endpointPort
    self.fingerprint = fingerprint
  }

  public func connect() async throws {
    try await perform { continuation in
      let monitor = NWPathMonitor(requiredInterfaceType: .wifi)
      monitor.pathUpdateHandler = { [weak self] path in self?.start(on: path) }
      return state.withLock { state in
        guard !state.closed, state.connecting == nil, state.connection == nil else { return false }
        state.connecting = continuation
        state.monitor = monitor
        monitor.start(queue: queue)
        return true
      }
    }
  }

  private func start(on path: NWPath) {
    let monitor = state.withLock { state in
      defer { state.monitor = nil }
      return state.monitor
    }
    guard let monitor else { return }
    monitor.cancel()
    guard let (interface, local) = wifiLink(on: path) else {
      fail(Failure.wifi)
      return
    }

    let tls = NWProtocolTLS.Options()
    let options = tls.securityProtocolOptions
    sec_protocol_options_set_min_tls_protocol_version(options, .TLSv12)
    sec_protocol_options_set_tls_resumption_enabled(options, false)
    sec_protocol_options_set_verify_block(options, { [weak self, fingerprint] _, trust, complete in
      let peerTrust = sec_trust_copy_ref(trust).takeRetainedValue()
      guard let self, let chain = SecTrustCopyCertificateChain(peerTrust) as? [SecCertificate],
        chain.count == 1, let certificate = chain.first,
        Data(SHA256.hash(data: SecCertificateCopyData(certificate) as Data)) == fingerprint
      else {
        complete(false)
        self?.fail(Failure.certificate)
        return
      }
      state.withLock { $0.certificateVerified = true }
      complete(true)
    }, queue)

    let parameters = NWParameters(tls: tls)
    parameters.requiredInterface = interface
    parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(local), port: .any)
    parameters.preferNoProxies = true
    let connection = NWConnection(host: .ipv4(peer), port: port, using: parameters)
    connection.stateUpdateHandler = { [weak self] status in
      self?.handle(status)
    }
    state.withLock { state in
      guard !state.closed else { return }
      state.connection = connection
      connection.start(queue: queue)
    }
  }

  private func handle(_ status: NWConnection.State) {
    switch status {
    case .ready:
      guard state.withLock({ $0.certificateVerified }) else { fail(Failure.certificate); return }
      let continuation = state.withLock { state in
        defer { state.connecting = nil }
        return state.connecting
      }
      continuation?.resume()
    case .waiting:
      // Network.framework may wait while the local network permission prompt is open.
      if state.withLock({ $0.connection?.currentPath?.unsatisfiedReason == .localNetworkDenied }) {
        fail(Failure.permission)
      }
    case .failed, .cancelled:
      fail(ShaftTransferError.interrupted)
    default:
      break
    }
  }

  public func read(count: Int) async throws -> Data {
    guard count >= 0 else { throw ShaftTransferError.invalidResponse }
    if count == 0 { return Data() }
    return try await perform { continuation in
      state.withLock { state in
        guard let connection = state.connection, state.connecting == nil, state.reader == nil
        else { return false }
        state.reader = continuation
        receive(from: connection, remaining: count)
        return true
      }
    }
  }

  private func receive(from connection: NWConnection, remaining: Int) {
    let length = min(remaining, 64 * 1024)
    connection.receive(minimumIncompleteLength: 1, maximumLength: length) {
      [weak self] data, _, complete, error in
      guard let self else { return }
      guard error == nil, let data, !data.isEmpty, !complete || data.count == remaining else {
        fail(ShaftTransferError.interrupted)
        return
      }
      let result = state.withLock { state -> (CheckedContinuation<Data, Error>, Data)? in
        guard let reader = state.reader else { return nil }
        state.buffer.append(data)
        if data.count < remaining {
          receive(from: connection, remaining: remaining - data.count)
          return nil
        }
        defer { state.reader = nil; state.buffer = Data() }
        return (reader, state.buffer)
      }
      if let (reader, bytes) = result { reader.resume(returning: bytes) }
    }
  }

  public func write(_ data: Data) async throws {
    try await perform { continuation in
      state.withLock { state in
        guard let connection = state.connection, state.connecting == nil, state.writer == nil
        else { return false }
        state.writer = continuation
        connection.send(content: data, completion: .contentProcessed { [weak self] error in
          guard let self else { return }
          guard error == nil else { fail(ShaftTransferError.interrupted); return }
          let writer = self.state.withLock { state in
            defer { state.writer = nil }
            return state.writer
          }
          writer?.resume()
        })
        return true
      }
    }
  }

  private func perform<Value: Sendable>(
    _ start: @Sendable (CheckedContinuation<Value, Error>) -> Bool
  ) async throws -> Value {
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      let value: Value = try await withCheckedThrowingContinuation { continuation in
        if !start(continuation) { continuation.resume(throwing: ShaftTransferError.interrupted) }
      }
      try Task.checkCancellation()
      return value
    } onCancel: { close() }
  }

  public func close() {
    fail(CancellationError())
  }

  // Atomically take all waiters so late network callbacks cannot resume them a second time.
  private func fail(_ error: any Error) {
    let pending = state.withLock { state in
      defer { state = State(closed: true) }
      return state
    }
    pending.monitor?.cancel()
    pending.connection?.cancel()
    pending.connecting?.resume(throwing: error)
    pending.reader?.resume(throwing: error)
    pending.writer?.resume(throwing: error)
  }

  private func wifiLink(on path: NWPath) -> (NWInterface, IPv4Address)? {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0, let first = list else { return nil }
    defer { freeifaddrs(first) }
    let remote = peer.rawValue.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }
    var cursor = list
    while let entry = cursor?.pointee {
      cursor = entry.ifa_next
      guard let address = entry.ifa_addr, let netmask = entry.ifa_netmask,
        address.pointee.sa_family == AF_INET, entry.ifa_flags & UInt32(IFF_UP) != 0,
        let interface = path.availableInterfaces.first(where: {
          $0.type == .wifi && $0.name == String(cString: entry.ifa_name)
        })
      else { continue }
      let local = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
      let mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
      let prefix = mask.nonzeroBitCount
      guard (1...31).contains(prefix), UInt32(bigEndian: mask) == UInt32.max << (32 - prefix),
        local != 0, local != remote, (local & mask) == (remote & mask),
        let ip = withUnsafeBytes(of: local, { IPv4Address(Data($0)) })
      else { continue }
      return (interface, ip)
    }
    return nil
  }
}
#endif
