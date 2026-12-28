import AVFoundation
import Network
import Observation
import QuartzCore

/// Prefer a reachable private interface, including a routed private VPN. Do not pin a stale address.
@MainActor @Observable final class LiveDesktop {
    let layer = AVSampleBufferDisplayLayer()
    private(set) var size: CGSize?
    private(set) var fps = 0
    @ObservationIgnored private var heard: CFTimeInterval = 0
    @ObservationIgnored private var channel: DesktopChannel?

    private nonisolated static func dial(_ offer: RemotePacket.VideoOffer) async throws -> DesktopChannel {
        guard offer.port != 0, let port = NWEndpoint.Port(rawValue: offer.port), offer.secret.count == 32
        else { throw DesktopChannel.Failure.invalid }
        return try await withThrowingTaskGroup(of: DesktopChannel?.self) { group in
            for address in offer.addresses.prefix(8) where DesktopChannel.isPrivate(address) {
                guard let ip = IPv4Address(address) else { continue }
                group.addTask {
                    let socket = NWConnection(host: .ipv4(ip), port: port, using: DesktopChannel.parameters())
                    let link = try DesktopChannel(socket, secret: offer.secret, server: false)
                    do {
                        try await link.authenticate()
                        try Task.checkCancellation()
                        return link
                    } catch { link.cancel(); return nil }
                }
            }
            group.addTask {
                try await Task.sleep(for: .seconds(6))
                throw DesktopChannel.Failure.timeout
            }
            defer { group.cancelAll() }
            while let next = try await group.next() {
                if let next { return next }
            }
            throw DesktopChannel.Failure.closed
        }
    }

    func stop() {
        channel?.cancel()
        channel = nil
        layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        layer.removeFromSuperlayer()
        size = nil
        fps = 0
    }

    func play(_ offer: RemotePacket.VideoOffer) async throws {
        let link = try await Self.dial(offer)
        try Task.checkCancellation()
        channel = link
        defer { if channel === link { stop() } }
        var format: CMVideoFormatDescription?
        var frames = 0
        var last = CACurrentMediaTime()
        heard = last
        let started = last
        let timeout = Task { @MainActor in
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(1))
                let now = CACurrentMediaTime()
                if now - heard > 8 || (size == nil && now - started > 17) {
                    link.cancel()
                    return
                }
            }
        }
        defer { timeout.cancel() }
        while !Task.isCancelled {
            let (kind, data) = try await link.read()
            try Task.checkCancellation()
            guard channel === link else { return }
            heard = CACurrentMediaTime()
            switch kind {
            case .ping: link.send(.pong)
            case .avc: format = try DesktopChannel.format(data)
            case .picture:
                guard let format else { throw DesktopChannel.Failure.invalid }
                let renderer = layer.sampleBufferRenderer
                guard renderer.status != .failed, !renderer.requiresFlushToResumeDecoding else {
                    throw DesktopChannel.Failure.closed
                }
                let sample = try DesktopChannel.sample(data, format: format)
                renderer.enqueue(sample)
                let dims = CMVideoFormatDescriptionGetDimensions(format)
                let current = CGSize(width: Int(dims.width), height: Int(dims.height))
                if size != current { size = current }
                frames += 1
            default: throw DesktopChannel.Failure.invalid
            }
            if heard - last >= 1 {
                fps = Int((Double(frames) / (heard - last)).rounded())
                frames = 0
                last = heard
            }
        }
    }
}
