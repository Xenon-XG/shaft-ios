import Foundation
import Testing

@testable import PixShaftCore

private let sampleCode = "shaft-transfer:2/10.0.1.7/49500/AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8=/AAECAwQFBgcICQoLDA0ODw=="

@Test func shaftTransferCodesCheckProtocolAddressPinAndNonce() throws {
  let code = try #require(ShaftTransferCode(rawValue: sampleCode))
  #expect(code.port == 49500)
  #expect(code.fingerprint == Data(0..<32))
  #expect(code.nonce == Data(0..<16))
  for address in ["127.0.0.1", "224.1.1.1", "0.0.0.0", "10.0.1.07", "example.com", "1.2.3", "10.0.0.256"] {
    #expect(ShaftTransferCode(rawValue: sampleCode.replacingOccurrences(of: code.address, with: address)) == nil)
  }
  #expect(ShaftTransferCode(rawValue: sampleCode.replacingOccurrences(of: ":2/", with: ":1/")) == nil)
  #expect(ShaftTransferCode(rawValue: sampleCode.replacingOccurrences(of: "49500", with: "65536")) == nil)
  #expect(ShaftTransferCode(rawValue: String(sampleCode.dropLast(7))) == nil)
}

private actor TransferFixture: ShaftTransferTransport {
  private var input: Data
  private(set) var writes: [Data] = []
  init(_ input: Data) { self.input = input }
  func connect() async throws {}
  func read(count: Int) async throws -> Data {
    let result = input.prefix(count)
    input = input.dropFirst(result.count)
    return Data(result)
  }
  func write(_ data: Data) async throws { writes.append(data) }
  nonisolated func close() {}
}

private func transferPayload(_ text: String, apply: UInt8 = 7) throws -> Data {
  let payload = try GzipBackup.encode(Data(text.utf8))
  var buffer = Data([1, 0, 0, 0, 12, 2])
  withUnsafeBytes(of: UInt64(payload.count).bigEndian) { buffer.append(contentsOf: $0) }
  return buffer + payload + Data([apply])
}

@MainActor
@Test func receiveShaftTransferVerifiesHandshakeAndAcknowledgesOnlyCompletedMerges() async throws {
  let code = try #require(ShaftTransferCode(rawValue: sampleCode))
  let stream = try TransferFixture(transferPayload(#"{"settings":{"themeType":"DARK_MODE"},"transferRecords":{"records":[]}}"#))
  let receiver = ShaftTransferReceiver(transport: stream)
  var events: [ShaftTransferProgress] = []
  var applied = false
  try await receiver.receive(code: code, owner: 257) { events.append($0) } restore: { archive in
    #expect(archive.preferences?.appearance == "深色")
    #expect(await stream.writes.count == 2)
    applied = true
  }
  #expect(applied)
  #expect(events == [.connecting, .waiting("000012"), .preparing, .receiving(100), .applying])
  #expect(await stream.writes == [code.nonce + Data([0, 0, 0, 0, 0, 0, 1, 1]), Data([6]), Data([3])])
}

@MainActor
@Test func shaftTransferRejectsMismatchesAndMissingCommitFramesBeforeMerging() async throws {
  let code = try #require(ShaftTransferCode(rawValue: sampleCode))
  let valid = #"{"settings":{"themeType":"DARK_MODE"},"transferRecords":{"records":[]}}"#
  let fixtures: [(Data, UInt8?)] = [
    (Data([4]), nil),
    (Data([1, 0, 16, 0, 0]), nil),
    (Data([1, 0, 0, 0, 0, 2]) + Data(repeating: 255, count: 8), 6),
    (try transferPayload(valid, apply: 5), 6),
    (try transferPayload(#"{"settings":{"themeType":"DARK_MODE"}}"#), 5),
    (try transferPayload(#"{"settings":false,"transferRecords":{}}"#), 5),
    (try transferPayload(#"{"settings":{},"transferRecords":[]}"#), 5)
  ]
  for (input, lastFlag) in fixtures {
    let stream = TransferFixture(input)
    do {
      try await ShaftTransferReceiver(transport: stream).receive(code: code, owner: 257) { _ in } restore: { _ in
        Issue.record("Rejected a transfer after applying it")
      }
      Issue.record("Accepted an invalid transfer")
    } catch {
      let frames = await stream.writes
      #expect(frames.dropFirst().last?.first == lastFlag)
    }
  }
}
