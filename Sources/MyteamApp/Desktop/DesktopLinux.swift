import Foundation
import CryptoKit
import MyteamCore
import MyteamDesktop

enum LinuxReadiness: String, Sendable {
    case ready = "READY", missing = "MISSING", ffmpeg = "NOFFMPEG", wayland = "WAYLAND"
    case session = "NOSESSION", dialog = "NODIALOG", root = "ROOT", restricted = "RESTRICTED"
    case failed = "FAILED", apt = "APT"
    case paired = "PAIRED", revoked = "REVOKED"

    var explanation: String {
        switch self {
        case .ready: "高速组件已就绪。普通共享需现场确认。自己的电脑可以配对直连。"
        case .paired: "已配对这台 Mac。桌面解锁时可直接连接，无需现场确认。"
        case .revoked: "远端已撤销这台 Mac 的直连。请用 SSH 密码重新验证。"
        case .missing: "可以请对方安装高速组件，通过 SSH 共享桌面，无需开启 VNC。"
        case .apt: "缺少 FFmpeg。对方同意后将打开 Ubuntu 软件安装器，需在远端确认安装。"
        case .ffmpeg: "远端缺少 FFmpeg。请对方通过系统软件中心安装后重新验证，或使用已有 VNC。"
        case .wayland: "当前为 Wayland。高速组件需要 Xorg 会话；已有兼容的 VNC 服务仍可连接。"
        case .session: "没有找到该账户已解锁的本地图形会话。请对方登录并解锁 Xorg 桌面。"
        case .dialog: "远端需要 Zenity 才能显示同意和停止共享窗口。请对方安装后重试。"
        case .root: "请以桌面所属的普通用户登录，不能用 root 安装或共享。"
        case .restricted: "当前为桌面专用密钥。安装或更新组件前请改用 SSH 密码验证。"
        case .failed: "未能检查 Linux 桌面。高速组件需要 Python 3、systemd 和 Xorg，也可使用已有 VNC。"
        }
    }

    static func response(_ text: String) -> Self {
        guard let last = text.split(whereSeparator: \.isNewline).last, last.hasPrefix("MYTEAM-") else { return .failed }
        return Self(rawValue: String(last.dropFirst(7))) ?? .failed
    }
}

@MainActor struct LinuxDesktopPackage {
    let payload: Data
    let digest: String
    let setup: String

    init() throws {
        func source(_ name: String) throws -> String {
            guard let url = Portrait.resources.url(forResource: name, withExtension: "py", subdirectory: "LinuxDesktop") else {
                throw ClientError("应用包缺少 Linux 共享组件。")
            }
            return try String(contentsOf: url, encoding: .utf8)
        }
        let common = try source("session") + "\n"
        setup = common + (try source("setup"))
        payload = Data((common + (try source("host"))).utf8)
        digest = SHA256.hash(data: payload).map { String(format: "%02x", $0) }.joined()
    }

    func command(install: Bool) -> String {
        let script = setup.replacingOccurrences(of: "'", with: "'\\''")
        return "/usr/bin/python3 -I -c '\(script)' \(install ? "install" : "check") \(digest)"
    }

    static let launch = #"exec /usr/bin/python3 -I "$HOME/.local/share/myteam-desktop/host.py" --myteam-share"#

    // A forced command never evaluates the supplied SSH command. Only fixed operations are available.
    static let limitedCommand = #"case "$SSH_ORIGINAL_COMMAND" in *--myteam-share) exec /usr/bin/python3 -I "$HOME/.local/share/myteam-desktop/host.py" --myteam-share ;; *" check "*) if test -f "$HOME/.local/share/myteam-desktop/host.py" && test "$(sha256sum "$HOME/.local/share/myteam-desktop/host.py" | cut -c1-64)" = "${SSH_ORIGINAL_COMMAND##* }"; then echo MYTEAM-READY; else echo MYTEAM-RESTRICTED; fi ;; *) uname -s ;; esac"#

    func install(_ p: DesktopProfile, password: String?) async throws -> LinuxReadiness {
        let process = Process(), input = Pipe(), output = Pipe()
        process.arguments = try DesktopSSH.authentication(p, password: password) + p.sshOptions() + [p.host, command(install: true)]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let reader = output.fileHandleForReading, writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        guard fcntl(reader.fileDescriptor, F_SETFL, O_NONBLOCK) == 0 else { throw ClientError("无法打开安装通道。") }
        let source = try DesktopSSH.start(process, profile: p, password: password)
        defer {
            source?.cancel()
            try? writer.close()
            if process.isRunning { process.terminate() }
        }
        let deadline = ContinuousClock.now + .seconds(190)
        var data = Data(), sent = false
        var buf = [UInt8](repeating: 0, count: 1024)
        while true {
            try Task.checkCancellation()
            guard ContinuousClock.now < deadline, data.count < 4096 else { throw ClientError("远端确认超时，请重新检查连接。") }
            let n = Darwin.read(reader.fileDescriptor, &buf, buf.count)
            if n == 0 { break }
            if n < 0 {
                guard errno == EAGAIN || errno == EINTR else { throw ClientError("安装通道已断开。") }
                try await Task.sleep(for: .milliseconds(60))
                continue
            }
            data.append(contentsOf: buf.prefix(n))
            if !sent && data == Data("MYTEAM-SEND\n".utf8) {
                try Task.checkCancellation()
                sent = true
                // No component bytes leave the Mac until the on-device dialog is accepted.
                let package = payload
                try await Task.detached {
                    try writer.write(contentsOf: package)
                    try writer.close()
                }.value
            }
        }
        let reply = String(decoding: data, as: UTF8.self)
        if reply.hasSuffix("MYTEAM-DENIED\n") { throw ClientError("对方未同意、已锁屏或确认超时，未安装。") }
        if reply.hasSuffix("MYTEAM-BADHASH\n") { throw ClientError("传输校验失败，未替换远端组件。") }
        if reply.hasSuffix("MYTEAM-UNSAFE\n") { throw ClientError("远端安装路径异常，已保留原文件。") }
        if !sent && LinuxReadiness.response(reply) != .ready {
            let why = LinuxReadiness.response(reply)
            throw ClientError(why == .failed ? "未能安装，请重新验证 SSH 和 Linux 桌面。" : why.explanation)
        }
        guard !sent || reply.hasSuffix("MYTEAM-INSTALLED\n") else { throw ClientError("安装中断，请重新验证。") }
        let verified = try await DesktopSSH.linuxStatus(p, password: password)
        guard verified == .ready else { throw ClientError("安装后检查未通过。\(verified.explanation)") }
        return verified
    }
}
