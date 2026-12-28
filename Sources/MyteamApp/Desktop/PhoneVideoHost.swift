import Foundation
import Network
import MyteamCore
import ScreenCaptureKit
import VideoToolbox

@MainActor final class PhoneVideoHost {
    private let target: String
    private let authorized: @MainActor () -> Bool
    private let secret = DesktopChannel.randomKey()
    private let listener: NWListener
    private var connection: DesktopChannel?
    private var remote: DesktopSession?
    private var source: SCStream?
    private var encoder: ScreenEncoder?
    private var expiry: Task<Void, Never>?
    private var task: Task<Void, Never>?
    private var stopped = false

    init(target: String, authorized: @escaping @MainActor () -> Bool) throws {
        self.target = target
        self.authorized = authorized
        listener = try NWListener(using: DesktopChannel.parameters())
    }

    static func addresses() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var ips = [String]()
        var cursor = list
        while let item = cursor?.pointee {
            cursor = item.ifa_next
            guard item.ifa_flags & UInt32(IFF_UP) != 0, let address = item.ifa_addr,
                  address.pointee.sa_family == AF_INET else { continue }
            let name = String(cString: item.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("utun") || name.hasPrefix("bridge") else { continue }
            var bytes = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &bytes, socklen_t(bytes.count),
                              nil, 0, NI_NUMERICHOST) == 0 else { continue }
            let addressText = String(decoding: bytes.prefix { $0 != 0 }.map(UInt8.init(bitPattern:)), as: UTF8.self)
            if DesktopChannel.isPrivate(addressText), !ips.contains(addressText) { ips.append(addressText) }
        }
        return Array(ips.prefix(8))
    }

    func offer() async throws -> RemotePacket.VideoOffer {
        let addresses = Self.addresses()
        guard authorized(), !addresses.isEmpty else { throw DesktopChannel.Failure.closed }
        listener.newConnectionHandler = { [weak self] socket in
            Task { @MainActor in
                guard let self, !self.stopped, self.connection == nil, self.authorized(),
                      case .hostPort(.ipv4(let ip), _) = socket.endpoint,
                      DesktopChannel.isPrivate(ip.debugDescription.components(separatedBy: "%")[0]),
                      let channel = try? DesktopChannel(socket, secret: self.secret, server: true)
                else { socket.cancel(); return }
                self.connection = channel
                self.task = Task { await self.serve(channel) }
            }
        }
        listener.start(queue: .global(qos: .userInitiated))
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(12)) } catch { return }
            self?.stop()
        }
        for _ in 0..<50 {
            guard !stopped else { break }
            // NWListener may report .any (zero) before the kernel assigns a port.
            if let port = listener.port, port.rawValue != 0 {
                return .init(addresses: addresses, port: port.rawValue, secret: secret)
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        stop()
        throw DesktopChannel.Failure.timeout
    }

    private func serve(_ channel: DesktopChannel) async {
        defer { stop() }
        do {
            try await channel.authenticate()
            guard authorized(), !stopped else { return }
            listener.cancel()
            expiry?.cancel()
            if target == "mac" {
                try await capture(channel)
            } else {
                guard let p = PhoneDesktop.profiles.first(where: { $0.id.uuidString == target }),
                      DesktopPairingFlow.isPaired(p) else { return }
                let session = DesktopSession()
                session.forwardVideo = channel
                remote = session
                session.reconnect(p, mode: .automatic, localPointer: false, viewer: true)
            }
            while !Task.isCancelled && authorized() {
                if let remote, remote.error != nil || !remote.connecting && remote.receivedFrames == 0 { return }
                if target != "mac", !PhoneDesktop.profiles.contains(where: {
                    $0.id.uuidString == target && DesktopPairingFlow.isPaired($0)
                }) { return }
                channel.send(.ping)
                let timer = Task {
                    do { try await Task.sleep(for: .seconds(7)) } catch { return }
                    channel.cancel()
                }
                let (kind, _) = try await channel.read()
                timer.cancel()
                guard kind == .pong else { return }
                try await Task.sleep(for: .seconds(1))
            }
        } catch { return }
    }

    private func capture(_ channel: DesktopChannel) async throws {
        guard CGPreflightScreenCaptureAccess() else { throw DesktopChannel.Failure.closed }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }),
              authorized(), !stopped else { throw DesktopChannel.Failure.closed }
        let native = CGDisplayCopyDisplayMode(display.displayID)?.pixelWidth ?? display.width
        let config = SCStreamConfiguration()
        config.width = min(2560, native) & ~1
        config.height = (config.width * display.height / max(1, display.width)) & ~1
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.queueDepth = 3
        config.showsCursor = true
        config.capturesAudio = false
        let encoder = try ScreenEncoder(channel, width: config.width, height: config.height)
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let stream = SCStream(filter: filter, configuration: config, delegate: encoder)
        try stream.addStreamOutput(encoder, type: .screen, sampleHandlerQueue: DispatchQueue(label: "Myteam.screen.encode", qos: .userInitiated))
        self.encoder = encoder
        self.source = stream
        try await stream.startCapture()
        if stopped { try? await stream.stopCapture() }
    }

    func stop() {
        guard !stopped else { return }
        stopped = true
        listener.cancel()
        connection?.cancel()
        connection = nil
        expiry?.cancel()
        task?.cancel()
        task = nil
        remote?.disconnect()
        remote = nil
        if let source { Task { try? await source.stopCapture() } }
        source = nil
        encoder = nil
    }
}

/// Capture and compress without visiting the UI thread. No screen, audio or video files are written.
final class ScreenEncoder: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let session: VTCompressionSession
    private let channel: DesktopChannel
    private let capacity = DispatchSemaphore(value: 3)

    init(_ channel: DesktopChannel, width: Int, height: Int) throws {
        self.channel = channel
        var codec: VTCompressionSession?
        let spec = [kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true] as CFDictionary
        let result = VTCompressionSessionCreate(allocator: nil, width: Int32(width), height: Int32(height),
            codecType: kCMVideoCodecType_H264, encoderSpecification: spec, imageBufferAttributes: nil,
            compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &codec)
        guard result == noErr, let codec else { throw DesktopChannel.Failure.invalid }
        session = codec
        super.init()
        let settings: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
            kVTCompressionPropertyKey_ExpectedFrameRate: 60,
            kVTCompressionPropertyKey_AverageBitRate: 14_000_000,
            kVTCompressionPropertyKey_MaxKeyFrameInterval: 120
        ]
        guard VTSessionSetProperties(codec, propertyDictionary: settings as CFDictionary) == noErr,
              VTCompressionSessionPrepareToEncodeFrames(codec) == noErr else { throw DesktopChannel.Failure.invalid }
    }
    deinit { VTCompressionSessionInvalidate(session) }
    func stream(_ stream: SCStream, didStopWithError error: Error) { channel.cancel() }
    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid, let buffer = sampleBuffer.imageBuffer,
              let info = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo:Any]],
              let status = info.first?[.status] as? Int, status == SCFrameStatus.complete.rawValue else { return }
        encode(buffer, time: sampleBuffer.presentationTimeStamp)
    }
    func encode(_ buffer: CVPixelBuffer, time: CMTime) {
        guard capacity.wait(timeout: .now()) == .success else { return }
        let code = VTCompressionSessionEncodeFrame(session, imageBuffer: buffer, presentationTimeStamp: time,
            duration: .invalid, frameProperties: nil, infoFlagsOut: nil) { [channel, capacity] status, _, sample in
            defer { capacity.signal() }
            guard status == noErr, let sample, let block = sample.dataBuffer else { channel.cancel(); return }
            let entries = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString:Any]]
            if entries?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true,
               let format = sample.formatDescription,
               let atoms = CMFormatDescriptionGetExtension(format, extensionKey: kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms) as? [String: Any],
               let avcc = atoms["avcC"] as? Data { channel.send(.avc, avcc) }
            let count = CMBlockBufferGetDataLength(block)
            guard count > 0, count <= DesktopChannel.maximum else { channel.cancel(); return }
            var data = Data(count: count)
            let result = data.withUnsafeMutableBytes {
                CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: count, destination: $0.baseAddress!)
            }
            if result == noErr { channel.send(.picture, data) } else { channel.cancel() }
        }
        if code != noErr { capacity.signal(); channel.cancel() }
    }
}
