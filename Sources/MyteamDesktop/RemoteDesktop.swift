import Foundation
import MyteamCore
import CommonCrypto

/// A connection profile contains routing information only. Passwords and frames never enter Archive.
public struct DesktopProfile: Codable, Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var name = ""
    public var host = ""
    public var user = ""
    public var sshPort = 22
    public var vncPort = 5900
    public var member: String?
    /// Set once a pairing command has been confirmed on the other computer.
    public var os: DesktopOS?
    public init() {}

    public func sshOptions() throws -> [String] {
        if user.wholeMatch(of: /(?:[0-9]{1,3}\.){3}[0-9]{1,3}/) != nil {
            throw ClientError("SSH 用户填成了 IP 地址。请把 IP 填到主机地址，SSH 用户填远端登录名。")
        }
        guard host.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]{0,252}/) != nil,
              user.wholeMatch(of: /[a-zA-Z0-9_][a-zA-Z0-9._-]{0,63}/) != nil,
              (1...65535).contains(sshPort), (1...65535).contains(vncPort) else {
            throw ClientError("请检查主机名、SSH 用户名和端口（1–65535）。")
        }
        return ["-F", "/dev/null", "-T", "-o", "StrictHostKeyChecking=yes", "-o", "UpdateHostKeys=no",
                "-o", "ConnectTimeout=8", "-o", "ServerAliveInterval=10", "-o", "ServerAliveCountMax=2",
                "-o", "NumberOfPasswordPrompts=1", "-o", "PreferredAuthentications=publickey,password",
                "-p", String(sshPort), "-l", user]
    }

    public func sshArguments(video: Bool = false) throws -> [String] {
        let common = try sshOptions()
        if video {
            guard vncPort == 5900 else { throw ClientError("极速模式要求 Windows 的 VNC 服务使用 5900 端口。") }
            return common + ["-W", "127.0.0.1:5901", host]
        }
        return common + ["-W", "127.0.0.1:\(vncPort)", host]
    }
}

public enum RemoteInput {
    public static func pointer(x: Int, y: Int, mask: UInt8) -> Data {
        Data([5, mask] + bytes16(x) + bytes16(y))
    }
    public static func key(_ symbol: UInt32, down: Bool) -> Data {
        var data = Data([4, down ? 1 : 0, 0, 0])
        withUnsafeBytes(of: symbol.bigEndian) { data.append(contentsOf: $0) }
        return data
    }
}

private func bytes16(_ value: Int) -> [UInt8] {
    [UInt8(truncatingIfNeeded: value >> 8), UInt8(truncatingIfNeeded: value)]
}

public struct DesktopFrame: Sendable {
    public let width, height: Int
    /// Little-endian 32-bit true colour, B G R X.
    public let pixels: Data
}

/// All H.264 reference frames must be decoded. Only presentation can skip stale surfaces.
public final class DesktopPresentationSlot<Frame: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var latest: Frame?
    public init() {}

    /// Exactly one main queue job should be scheduled while the slot is occupied.
    public func offer(_ frame: Frame) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let schedule = latest == nil
        latest = frame
        return schedule
    }

    public func take() -> Frame? {
        lock.lock()
        defer { latest = nil; lock.unlock() }
        return latest
    }
}

public struct DesktopLink: Sendable {
    public let roundTripMS: Double
    public let bitrate: Int
    public let localPointer: Bool
    public static let probeBytes = 131072

    public init(roundTripMS: Double, burstMS: Double, localPointer: Bool) {
        self.roundTripMS = roundTripMS
        self.localPointer = localPointer
        // A short burst is only a hint. Leave headroom for keyframes and input.
        let mbps = Double(Self.probeBytes) * 0.008 / max(1, burstMS)
        bitrate = mbps < 20 ? 8 : (localPointer || mbps < 36) ? 14 : 24
    }
}

/// RFC 6143. One reader owns this decoder. The transport must already be authenticated and encrypted.
public final class DesktopStream {
    private let receive: () throws -> Data
    private let send: (Data) throws -> Void
    private var buffer = Data()
    private var offset = 0
    private var width = 0, height = 0
    private var pixels = Data()
    private var refresh = true
    private let tight = TightDecoder()
    private let zlibStream = DesktopInflater()
    public private(set) var bytesReceived = 0
    public private(set) var link: DesktopLink?
    public init(receive: @escaping () throws -> Data, send: @escaping (Data) throws -> Void) {
        self.receive = receive
        self.send = send
    }

    private func read(_ n: Int) throws -> Data {
        guard n >= 0, n <= 64 * 1024 * 1024 else { throw ClientError("远程数据超出限制。") }
        if buffer.count - offset < n {
            buffer = Data(buffer.dropFirst(offset))
            offset = 0
            while buffer.count < n {
                let part = try receive()
                guard !part.isEmpty else { throw ClientError("远程连接已关闭。") }
                bytesReceived += part.count
                buffer.append(part)
            }
        }
        defer { offset += n }
        return buffer.subdata(in: offset..<(offset + n))
    }
    private func number(_ bytes: Int) throws -> Int {
        if buffer.count - offset < bytes {
            return try read(bytes).reduce(0) { $0 << 8 | Int($1) }
        }
        var value = 0
        for _ in 0..<bytes {
            value = (value << 8) | Int(buffer[offset])
            offset += 1
        }
        return value
    }
    private func skipText() throws {
        let size = try number(4)
        guard size <= 1_048_576 else { throw ClientError("远程文本超过限制。") }
        _ = try read(size)
    }
    private func resize(_ w: Int, _ h: Int, video: Bool = false) throws {
        guard w > 0, h > 0, w * h <= 16_777_216 else { throw ClientError("远程分辨率超出支持范围。") }
        width = w
        height = h
        pixels = video ? Data() : Data(count: w * h * 4)
        refresh = true
    }

    // Classic VNC uses bit-reversed key bytes. DES here is protocol compatibility, not transport security.
    private func response(_ password: String, _ challenge: Data) throws -> Data {
        guard (1...8).contains(password.utf8.count), password.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw ClientError("请使用 1–8 位可打印 ASCII 字符的独立 VNC 密码。")
        }
        var key = [UInt8](repeating: 0, count: 8)
        for (i, byte) in password.utf8.enumerated() {
            for bit in 0..<8 { key[i] |= ((byte >> bit) & 1) << (7 - bit) }
        }
        var out = [UInt8](repeating: 0, count: 16), written = 0
        let status = challenge.withUnsafeBytes { raw in
            CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmDES), CCOptions(kCCOptionECBMode),
                    key, 8, nil, raw.baseAddress, 16, &out, 16, &written)
        }
        guard status == kCCSuccess, written == 16 else { throw ClientError("系统无法完成 VNC 认证。") }
        return Data(out)
    }

    public func start(password: String, compact: Bool = false, video: Bool = false, localPointer: Bool = false) throws {
        let greeting = String(decoding: try read(12), as: UTF8.self)
        guard greeting.hasPrefix("RFB 003."), greeting.last == "\n",
              let minor = Int(greeting.dropFirst(8).prefix(3)), minor >= 3 else {
            throw ClientError("目标端口未提供兼容的 VNC 服务。")
        }
        let version = minor >= 8 ? 8 : minor >= 7 ? 7 : 3
        try send(Data("RFB 003.00\(version)\n".utf8))
        let unsupported = ClientError("服务器需启用标准 VNC 密码认证。请勿关闭身份验证。")
        // Zero security types means the server refused the connection and sends its reason.
        func refused() throws -> ClientError {
            let length = try number(4)
            let reason = length > 0 && length < 4096 ? String(decoding: try read(length), as: UTF8.self) : ""
            return ClientError("远端 VNC 拒绝了连接\(reason.isEmpty ? "" : "：" + reason)。Windows 上请在 TightVNC → Access Control 勾选「Allow loopback connections」。")
        }
        if version == 3 {
            let type = try number(4)
            if type == 0 { throw try refused() }
            guard type == 2 else { throw unsupported }
        } else {
            let count = try number(1)
            if count == 0 { throw try refused() }
            guard try read(count).contains(2) else { throw unsupported }
            try send(Data([2]))
        }
        try send(response(password, read(16)))
        guard try number(4) == 0 else { throw ClientError("VNC 验证失败，请检查独立桌面密码。") }
        try send(Data([1])) // share the existing desktop
        let w = try number(2), h = try number(2)
        try resize(w, h, video: video)
        _ = try read(16)
        let nameSize = try number(4)
        guard nameSize <= 1_048_576 else { throw ClientError("远程文本超过限制。") }
        let name = try read(nameSize)
        if video {
            // Older hosts switch directly to FLV. Never send extensions to a standard VNC server.
            if name == Data("MyteamVideo/2".utf8) {
                let start = ProcessInfo.processInfo.systemUptime
                try send(Data([251, 2]))
                guard try read(4) == Data("MTV2".utf8) else { throw ClientError("视频协商失败，请重新连接。") }
                let first = ProcessInfo.processInfo.systemUptime
                _ = try read(DesktopLink.probeBytes)
                let end = ProcessInfo.processInfo.systemUptime
                let result = DesktopLink(roundTripMS: (first-start)*1000, burstMS: (end-first)*1000, localPointer: localPointer)
                try send(Data([UInt8(result.bitrate), localPointer ? 1 : 0]))
                link = result
            }
            return
        }
        try send(Data([0,0,0,0, 32,24,0,1, 0,255,0,255,0,255, 16,8,0,0,0,0]))
        // CopyRect, optional lossless Tight, zlib, Hextile, raw, resize, compression level 1.
        let encodings: [Int32] = compact ? [1, 7, 6, 5, 0, -223, -255] : [1, 6, 5, 0, -223, -255]
        var message = Data([2,0,0,UInt8(encodings.count)])
        for encoding in encodings {
            withUnsafeBytes(of: encoding.bigEndian) { message.append(contentsOf: $0) }
        }
        try send(message)
    }

    public var desktopSize: (width: Int, height: Int) { (width, height) }

    /// Linux uses a dedicated session over SSH with on-device consent. It does not speak RFB.
    public func startLinux() throws -> (mayControl: Bool, gpu: Bool) {
        switch try read(4) {
        case Data("DENY".utf8): throw ClientError("对方未同意本次共享或确认已超时。")
        case Data("OFFL".utf8): throw ClientError("远端桌面未登录、已锁定或不支持当前会话。")
        case Data("FAIL".utf8): throw ClientError("无法启动 Linux 画面采集，请检查 Xorg 和 FFmpeg 编码器。")
        case Data("MTL1".utf8): break
        default: throw ClientError("Linux 共享组件未正确响应，请重新验证。")
        }
        try resize(number(2), number(2), video: true)
        let control = try number(1), gpu = try number(1)
        guard control <= 1 && gpu <= 1 else { throw ClientError("远端共享权限无效。") }
        return (control == 1, gpu == 1)
    }

    public func startVideo() throws {
        guard try read(13) == Data([70,76,86,1,1,0,0,0,9,0,0,0,0]) else {
            throw ClientError("没有收到 H.264 画面。请检查远端共享窗口或改用 VNC。")
        }
    }

    /// Read one bounded AVC sequence header or access unit, without waiting for the following frame.
    public func videoPacket() throws -> (configuration: Bool, data: Data) {
        let invalid = ClientError("无效的远程视频数据。")
        while true {
            let kind = try number(1), size = try number(3)
            guard size <= 8 * 1024 * 1024, kind == 9 || kind == 18 else { throw invalid }
            _ = try read(7) // timestamp and stream id
            if kind == 18 {
                _ = try read(size)
                guard try number(4) == size + 11 else { throw invalid }
                continue
            }
            guard size >= 5, try number(1) & 15 == 7 else { throw invalid }
            let type = try number(1)
            _ = try read(3)
            let data = try read(size-5)
            guard try number(4) == size + 11, type <= 1, !data.isEmpty else { throw invalid }
            return (type == 0, data)
        }
    }

    public func nextFrame() throws -> DesktopFrame {
        if refresh {
            try send(Data([3,0,0,0,0,0] + bytes16(width) + bytes16(height)))
            refresh = false
        }
        while true {
            switch try number(1) {
            case 0:
                _ = try read(1)
                let count = try number(2)
                let incremental = Data([3,1,0,0,0,0] + bytes16(width) + bytes16(height))
                if count == 0 {
                    try send(incremental)
                    continue
                }
                var area = 0
                for i in 0..<count {
                    let x = try number(2), y = try number(2), w = try number(2), h = try number(2)
                    let encoding = try number(4)
                    if encoding == 0xffff_ff21, i == count - 1 {
                        try resize(w, h)
                        break
                    }
                    area += w * h
                    guard w > 0, h > 0, x + w <= width, y + h <= height, area <= width * height * 4 else {
                        throw ClientError("远程图像区域无效。")
                    }
                    // Request one update ahead, after ruling out a standalone resize.
                    if i == 0 { try send(incremental) }
                    switch encoding {
                    case 0: try raw(x, y, w, h)
                    case 1: try copyRect(x, y, w, h)
                    case 5: try hextile(x, y, w, h)
                    case 6:
                        let data = try zlibStream.decode(read(number(4)), size: w*h*4)
                        blit(data, x, y, w, h)
                    case 7:
                        try tight.decode(x, y, w, h, stride: width, pixels: &pixels, number: number, read: read)
                    default: throw ClientError("不支持服务器使用的图像编码。")
                    }
                }
                return DesktopFrame(width: width, height: height, pixels: pixels)
            case 2: continue // bell
            case 3: _ = try read(3); try skipText()
            default: throw ClientError("无法识别远程桌面消息。")
            }
        }
    }

    private func raw(_ x: Int, _ y: Int, _ w: Int, _ h: Int) throws {
        blit(try read(w * h * 4), x, y, w, h)
    }

    private func copyRect(_ x: Int, _ y: Int, _ w: Int, _ h: Int) throws {
        let sx = try number(2), sy = try number(2)
        guard sx+w <= width, sy+h <= height else { throw ClientError("远程复制区域无效。") }
        pixels.withUnsafeMutableBytes { bytes in
            let base = bytes.baseAddress!
            for i in 0..<h {
                let row = y > sy ? h-1-i : i
                memmove(base + ((y+row)*width+x)*4, base + ((sy+row)*width+sx)*4, w*4)
            }
        }
    }

    private func blit(_ data: Data, _ x: Int, _ y: Int, _ w: Int, _ h: Int) {
        let stride = width * 4
        pixels.withUnsafeMutableBytes { dest in
            data.withUnsafeBytes { src in
                for line in 0..<h {
                    dest.baseAddress!.advanced(by: (y+line)*stride + x*4)
                        .copyMemory(from: src.baseAddress!.advanced(by: line*w*4), byteCount: w*4)
                }
            }
        }
    }

    private func hextile(_ x: Int, _ y: Int, _ w: Int, _ h: Int) throws {
        var back: UInt32?, fore: UInt32?
        func color() throws -> UInt32 { try read(4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) } }
        let invalid = ClientError("无效的 Hextile 图像。")
        for top in stride(from: y, to: y+h, by: 16) {
            for left in stride(from: x, to: x+w, by: 16) {
                let tw = min(16, x+w-left), th = min(16, y+h-top)
                let flags = try number(1)
                if flags & 1 != 0 { try raw(left, top, tw, th); continue }
                if flags & 2 != 0 { back = try color() }
                if flags & 4 != 0 { fore = try color() }
                guard let back else { throw invalid }
                fill(left, top, tw, th, back)
                if flags & 8 == 0 { continue }
                let count = try number(1)
                for _ in 0..<count {
                    let c = flags & 16 != 0 ? try color() : fore
                    let pos = try number(1), size = try number(1)
                    let dx = pos >> 4, dy = pos & 15, sw = (size >> 4)+1, sh = (size & 15)+1
                    guard let c, dx+sw <= tw, dy+sh <= th else { throw invalid }
                    fill(left+dx, top+dy, sw, sh, c)
                }
            }
        }
    }

    private func fill(_ x: Int, _ y: Int, _ w: Int, _ h: Int, _ color: UInt32) {
        let stride = width
        pixels.withUnsafeMutableBytes { bytes in
            let values = bytes.bindMemory(to: UInt32.self)
            for row in y..<(y+h) {
                let base = row * stride + x
                for k in 0..<w { values[base+k] = color }
            }
        }
    }
}

/// TightVNC stores its primary password DES-obfuscated with a fixed, public key. Reading it back over an
/// SSH session the user already authenticated lets Myteam open the desktop without asking for it again.
public enum TightVNCPassword {
    private static let key: [UInt8] = [0xE8, 0x4A, 0xD6, 0x60, 0xC4, 0x72, 0x1A, 0xE0]

    /// `hex` is the registry value `Password` (8 bytes). Returns nil unless it decodes to 1–8 printable ASCII.
    public static func reveal(hex: String) -> String? {
        let digits = Array(hex.lowercased().utf8)
        guard digits.count == 16 else { return nil }
        var block = [UInt8]()
        for i in stride(from: 0, to: 16, by: 2) {
            guard let byte = UInt8(String(decoding: digits[i..<i + 2], as: UTF8.self), radix: 16) else { return nil }
            block.append(byte)
        }
        guard let plain = crypt(block, encrypt: false) else { return nil }
        let bytes = plain.prefix { $0 != 0 }
        guard (1...8).contains(bytes.count), bytes.allSatisfy({ (32...126).contains($0) }) else { return nil }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Inverse of `reveal`, for checks.
    public static func obfuscate(_ password: String) -> String? {
        let bytes = Array(password.utf8)
        guard (1...8).contains(bytes.count) else { return nil }
        return crypt(bytes + [UInt8](repeating: 0, count: 8 - bytes.count), encrypt: true)?
            .map { String(format: "%02x", $0) }.joined()
    }

    private static func crypt(_ block: [UInt8], encrypt: Bool) -> [UInt8]? {
        var out = [UInt8](repeating: 0, count: 8), written = 0
        let status = CCCrypt(CCOperation(encrypt ? kCCEncrypt : kCCDecrypt), CCAlgorithm(kCCAlgorithmDES),
                             CCOptions(kCCOptionECBMode), key, 8, nil, block, 8, &out, 8, &written)
        return status == kCCSuccess && written == 8 ? out : nil
    }
}
