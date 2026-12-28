import Foundation
import Network
import CryptoKit
import CoreMedia

/// One reader, concurrent senders. The relay carries only a fresh session key and private addresses.
/// Protect the direction, order and contents of each record. No input or file protocol on this socket.
public final class DesktopChannel: @unchecked Sendable {
    public enum Kind: UInt8, Sendable { case challenge, answer, ping, pong, avc, picture }
    public enum Failure: Error { case closed, invalid, timeout }
    public static let maximum = 8 << 20
    public static func parameters() -> NWParameters {
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 5
        return NWParameters(tls: nil, tcp: tcp)
    }
    public static func isPrivate(_ address: String) -> Bool {
        guard let ip = IPv4Address(address) else { return false }
        let a = ip.rawValue[0], b = ip.rawValue[1]
        return a == 10 || (a == 172 && (16...31).contains(b)) || (a == 192 && b == 168)
            || (a == 100 && (64...127).contains(b))
    }
    public static func randomKey() -> Data { SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) } }
    private let socket: NWConnection
    private let key: SymmetricKey
    private let server: Bool
    private let lock = NSLock()
    private var sent: UInt64 = 0
    private var received: UInt64 = 0
    private var queued = 0
    private var closed = false

    public init(_ socket: NWConnection, secret: Data, server: Bool) throws {
        guard secret.count == 32 else { throw Failure.invalid }
        self.socket = socket
        self.server = server
        key = SymmetricKey(data: secret)
        socket.start(queue: .global(qos: .userInitiated))
    }
    public func cancel() {
        lock.withLock { closed = true }
        socket.cancel()
    }
    deinit { socket.cancel() }

    private func header(_ sequence: UInt64, outbound: Bool) -> Data {
        var data = Data([outbound == server ? 1 : 0])
        withUnsafeBytes(of: sequence.bigEndian) { data.append(contentsOf: $0) }
        return data
    }
    /// Never let a slow peer queue seconds of video in app memory or discard dependent P frames.
    public func send(_ kind: Kind, _ payload: Data = Data()) {
        do {
            try lock.withLock {
                guard !closed, payload.count <= Self.maximum, queued < 6 else { throw Failure.closed }
                var plain = Data([kind.rawValue])
                plain.append(payload)
                guard let encrypted = try AES.GCM.seal(plain, using: key, authenticating: header(sent, outbound: true)).combined
                else { throw Failure.invalid }
                var record = withUnsafeBytes(of: UInt32(encrypted.count).bigEndian) { Data($0) }
                record.append(encrypted)
                sent += 1
                queued += 1
                socket.send(content: record, completion: .contentProcessed { [weak self] error in
                    guard let self else { return }
                    self.lock.withLock { self.queued -= 1 }
                    if error != nil { self.cancel() }
                })
            }
        } catch { cancel() }
    }
    private func exact(_ count: Int) async throws -> Data {
        try Task.checkCancellation()
        return try await withCheckedThrowingContinuation { continuation in
            socket.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
                guard error == nil, let data, data.count == count else {
                    continuation.resume(throwing: Failure.closed)
                    return
                }
                continuation.resume(returning: data)
            }
        }
    }
    public func read() async throws -> (Kind, Data) {
        try await withTaskCancellationHandler {
            let size = try await exact(4).reduce(0) { $0 * 256 + Int($1) }
            guard (29...Self.maximum + 29).contains(size) else { throw Failure.invalid }
            let box = try AES.GCM.SealedBox(combined: try await exact(size))
            let plain = try AES.GCM.open(box, using: key, authenticating: header(received, outbound: false))
            guard let first = plain.first, let kind = Kind(rawValue: first) else { throw Failure.invalid }
            received += 1
            return (kind, Data(plain.dropFirst()))
        } onCancel: { self.cancel() }
    }

    public func authenticate() async throws {
        if server {
            let token = Self.randomKey()
            send(.challenge, token)
            let (kind, echo) = try await read()
            guard kind == .answer, echo == token else { throw Failure.invalid }
        } else {
            let (kind, token) = try await read()
            guard kind == .challenge, token.count == 32 else { throw Failure.invalid }
            send(.answer, token)
        }
    }

    /// AVCC from both MyteamVideoHost/FFmpeg and VideoToolbox. Validate before allocating a display surface.
    public static func format(_ avcc: Data) throws -> CMVideoFormatDescription {
        guard avcc.count >= 11, avcc[0] == 1, avcc[4] & 3 == 3, avcc[5] & 31 == 1 else { throw Failure.invalid }
        let s = Int(avcc[6]) * 256 + Int(avcc[7])
        guard s > 0, 11+s <= avcc.count, avcc[8+s] == 1 else { throw Failure.invalid }
        let p = Int(avcc[9+s]) * 256 + Int(avcc[10+s])
        guard p > 0, 11+s+p <= avcc.count else { throw Failure.invalid }
        var format: CMVideoFormatDescription?
        let status = avcc.withUnsafeBytes { bytes -> OSStatus in
            let base = bytes.bindMemory(to: UInt8.self).baseAddress!
            return CMVideoFormatDescriptionCreateFromH264ParameterSets(allocator: nil, parameterSetCount: 2,
                parameterSetPointers: [base+8, base+11+s], parameterSetSizes: [s,p],
                nalUnitHeaderLength: 4, formatDescriptionOut: &format)
        }
        guard status == noErr, let format else { throw Failure.invalid }
        let size = CMVideoFormatDescriptionGetDimensions(format)
        guard (1...8192).contains(size.width), (1...8192).contains(size.height),
              Int(size.width) * Int(size.height) <= 16_777_216 else { throw Failure.invalid }
        return format
    }

    public static func sample(_ data: Data, format: CMVideoFormatDescription) throws -> CMSampleBuffer {
        let n = data.count
        var block: CMBlockBuffer?
        guard n > 0, n <= maximum, CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil,
            blockLength: n, blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
            dataLength: n, flags: 0, blockBufferOut: &block) == noErr, let block else { throw Failure.invalid }
        let status = data.withUnsafeBytes {
            CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block, offsetIntoDestination: 0, dataLength: n)
        }
        var sample: CMSampleBuffer?
        guard status == noErr, CMSampleBufferCreateReady(allocator: nil, dataBuffer: block,
            formatDescription: format, sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
            sampleSizeEntryCount: 1, sampleSizeArray: [n], sampleBufferOut: &sample) == noErr, let sample else {
            throw Failure.invalid
        }
        guard let entries = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true) as? [NSMutableDictionary],
              let first = entries.first else { throw Failure.invalid }
        first[kCMSampleAttachmentKey_DisplayImmediately] = true
        return sample
    }
}
