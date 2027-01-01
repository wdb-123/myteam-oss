import AppKit
import CoreImage
import ScreenCaptureKit
import MyteamDesktop
import MyteamCore

/// One pull-based viewer per phone. A missing close packet cannot keep SSH alive.
@MainActor final class PhoneDesktop {
    static var profiles: [DesktopProfile] {
        guard let data = UserDefaults.standard.data(forKey: "myteam.desktop.profiles.v1") else { return [] }
        return (try? JSONDecoder().decode([DesktopProfile].self, from: data)) ?? []
    }

    static func list() -> [RemotePacket.Option] {
        profiles.map { p in
            let title = p.name.isEmpty ? p.host : p.name
            let paired = DesktopPairingFlow.isPaired(p)
            return .init((paired ? "" : "unpaired-") + p.id.uuidString, title + " · " + (p.os?.rawValue ?? "电脑"))
        }
    }

    private(set) var viewerID: String?
    private(set) var previewOnly = false
    private var video: PhoneVideoHost?
    private var target: String?

    func offer(_ device: String, viewerID: String, authorized: @escaping @MainActor () -> Bool) async throws -> RemotePacket.VideoOffer {
        stop()
        self.viewerID = viewerID
        target = device
        let host = try PhoneVideoHost(target: device, authorized: authorized)
        video = host
        return try await host.offer()
    }
    private var session: DesktopSession?
    private var expiry: Task<Void, Never>?
    private var worker: Task<Void, Never>?

    func stop() {
        video?.stop()
        video = nil
        worker?.cancel()
        worker = nil
        expiry?.cancel()
        expiry = nil
        session?.disconnect()
        session = nil
        target = nil
        previewOnly = false
    }

    func request(_ device: String, viewerID: String?, highResolution: Bool, jpeg: Bool = false, respond: @escaping @MainActor (Data?, String?) async -> Void) {
        if video != nil || target != device || self.viewerID != viewerID { stop() }
        self.viewerID = viewerID
        target = device
        expiry?.cancel()
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(24)) } catch { return }
            self?.stop()
        }
        worker?.cancel()
        worker = Task { [weak self] in
            guard let self else { return }
            do {
                let data = try await self.frame(device, highResolution: highResolution, jpeg: jpeg)
                if !Task.isCancelled { await respond(data, nil) }
            } catch {
                guard !Task.isCancelled else { return }
                self.session?.disconnect()
                self.session = nil
                await respond(nil, error.localizedDescription)
            }
        }
    }

    static let noCapture = "Mac 未开启屏幕录制权限，请在 Mac 上允许 Myteam 录制屏幕。"

    private func frame(_ device: String, highResolution: Bool, jpeg: Bool) async throws -> Data {
        if device == "mac" {
            guard CGPreflightScreenCaptureAccess() else { throw ClientError(Self.noCapture) }
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            guard let screen = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
                throw ClientError("Mac 主屏幕暂不可用。")
            }
            let config = SCStreamConfiguration()
            let nativeWidth = CGDisplayCopyDisplayMode(screen.displayID)?.pixelWidth ?? screen.width
            config.width = highResolution && !jpeg ? min(2400, nativeWidth) : min(1280, nativeWidth)
            config.height = config.width * screen.height / max(1, screen.width)
            config.showsCursor = true
            let filter = SCContentFilter(display: screen, excludingWindows: [])
            let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
            return try await Task.detached { try Self.compress(CIImage(cgImage: image), hd: highResolution, jpeg: jpeg) }.value
        }
        guard let profile = Self.profiles.first(where: { $0.id.uuidString == device }),
              DesktopPairingFlow.isPaired(profile) else { throw ClientError("请先在 Mac 工作桌面配对这台电脑。") }
        let live = session ?? DesktopSession()
        if session == nil {
            session = live
            live.reconnect(profile, mode: .automatic, localPointer: false, viewer: true)
        }
        for _ in 0..<160 where live.connecting && live.frame == nil {
            try await Task.sleep(for: .milliseconds(100))
        }
        try Task.checkCancellation()
        guard let frame = live.latestVideo.map(DesktopImage.video) ?? live.frame else {
            if let reason = live.error {
                if reason.contains("SSH 登录失败") {
                    throw ClientError("这台电脑没有接受 Mac 的配对密钥。请在 Mac「工作桌面」检查账号并重新配对。")
                }
                throw ClientError(reason)
            }
            if live.connecting { throw ClientError("桌面连接超时。请检查远端网络和登录状态，再重新连接。") }
            // Paired preview is available independently of a saved VNC password.
            guard let system = live.detected?.system, system == .windows || system == .mac else {
                throw ClientError("已连通 SSH。请在 Mac 工作桌面完成桌面认证后重连。")
            }
            let result = await DesktopPairingFlow.thumbnail(profile, keyPath: DesktopPairingFlow.keyURL(profile).path)
            try Task.checkCancellation()
            guard case let .image(data) = result, let image = CIImage(data: data) else {
                throw ClientError("SSH 已连接。请先在 Mac「工作桌面」打开这台电脑，用已保存的桌面密码连接并勾选「记住桌面密码」。")
            }
            previewOnly = true
            return try Self.compress(image, hd: highResolution, jpeg: jpeg)
        }
        return try await Task.detached {
            switch frame {
            case let .video(surface):
                return try Self.compress(CIImage(cvPixelBuffer: surface.buffer), hd: highResolution, jpeg: jpeg)
            case let .bitmap(bitmap):
                let image = CIImage(bitmapData: bitmap.pixels, bytesPerRow: bitmap.width * 4,
                                    size: CGSize(width: bitmap.width, height: bitmap.height),
                                    format: .BGRA8, colorSpace: CGColorSpaceCreateDeviceRGB())
                return try Self.compress(image.settingAlphaOne(in: image.extent), hd: highResolution, jpeg: jpeg)
            }
        }.value
    }

    nonisolated static func thumbnail(_ frame: DesktopImage) throws -> Data {
        let source: CIImage
        switch frame {
        case .video(let surface): source = CIImage(cvPixelBuffer: surface.buffer)
        case .bitmap(let b):
            let image = CIImage(bitmapData: b.pixels, bytesPerRow: b.width * 4, size: CGSize(width:b.width, height:b.height),
                                format: .BGRA8, colorSpace: CGColorSpaceCreateDeviceRGB())
            source = image.settingAlphaOne(in: image.extent)
        }
        return try compact(source)
    }

    nonisolated static func compact(_ source: CIImage) throws -> Data {
        for edge in [480.0, 360.0, 240.0] {
            let factor = min(1, edge / max(source.extent.width, source.extent.height))
            let small = source.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey:factor, kCIInputAspectRatioKey:1])
            if let data = context.jpegRepresentation(of: small, colorSpace: CGColorSpaceCreateDeviceRGB(),
                options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption:0.7]),
                data.count <= 32_000 { return data }
        }
        throw ClientError("缩略图不可用。")
    }

    private nonisolated static let context = CIContext(options: [.cacheIntermediates: false])
    nonisolated static func compress(_ image: CIImage, hd: Bool, jpeg: Bool = false) throws -> Data {
        let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let still = hd && jpeg
        let sizes = still ? [(1280.0,0.7),(1280.0,0.6),(1024.0,0.6),(960.0,0.5),(760.0,0.45)]
                  : hd ? [(2400.0,0.78),(1920.0,0.65),(1600.0,0.57),(1280.0,0.55),(960.0,0.54),(760.0,0.5)]
                       : [(1280.0,0.65),(960.0,0.48),(760.0,0.38),(512.0,0.25),(320.0,0.2)]
        for (edge, quality) in sizes {
            try Task.checkCancellation()
            let factor = min(1, edge / max(image.extent.width, image.extent.height))
            let scaled = factor == 1 ? image : image.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: factor, kCIInputAspectRatioKey: 1])
            let options = [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: quality]
            if hd, !jpeg, let data = context.heifRepresentation(of: scaled, format: .RGBA8, colorSpace: space, options: options),
               !data.isEmpty {
                if data.count <= RemotePacket.screenLimit { return data }
                continue
            }
            if let data = context.jpegRepresentation(of: scaled, colorSpace: space,
                options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: quality]),
               data.count <= (hd ? RemotePacket.screenLimit : 34_000) { return data }
        }
        throw ClientError("画面编码失败，请重新连接。")
    }
}
