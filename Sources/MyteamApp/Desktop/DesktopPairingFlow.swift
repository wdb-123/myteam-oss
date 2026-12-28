import AppKit
import MyteamCore
import MyteamDesktop

/// Mac side of one-time pairing. The other computer runs the shown command once; afterwards
/// Myteam signs in with this card's private key only. No password is read or stored here.
@MainActor enum DesktopPairingFlow {
    static func keyURL(_ p: DesktopProfile) -> URL { DesktopSSH.key(p).appendingPathExtension("owner") }

    static func isPaired(_ p: DesktopProfile) -> Bool { DesktopSSH.hasOwnerKey(p) }

    static func key(for p: DesktopProfile) async throws -> DesktopPairing.Key {
        _ = try p.sshOptions()
        return try DesktopPairing.key(try await DesktopSSH.publicKey(at: keyURL(p)))
    }

    /// Checks the typed code against the host key Myteam actually reaches, then records that key.
    static func trust(_ p: DesktopProfile, code typed: String) async throws {
        _ = try p.sshOptions()
        let typed = DesktopPairing.normalize(typed)
        guard typed.count == 12 else { throw ClientError("配对码是 12 位，形如 AB12-CD34-EF56。") }
        let scan = try await tool("/usr/bin/ssh-keyscan", ["-T", "6", "-t", "ed25519", "-p", String(p.sshPort), p.host])
        guard let found = DesktopPairing.scanned(scan, host: p.host, port: p.sshPort) else {
            throw ClientError("连不上 \(p.host):\(p.sshPort) 的 SSH 服务。请确认对方已开启 SSH（macOS 为「远程登录」），且两台电脑网络互通。")
        }
        guard found.code == typed else {
            throw ClientError("配对码不一致。请核对对方屏幕上的配对码；若确认无误，可能连到了别的电脑，请先不要继续。")
        }
        let file = URL.homeDirectory.appendingPathComponent(".ssh/known_hosts")
        let label = String(found.line.split(separator: " ")[0])
        let existing = (try? await tool("/usr/bin/ssh-keygen", ["-F", label, "-f", file.path])) ?? ""
        let known = existing.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }
        if known.contains(where: { $0.contains(" ssh-ed25519 ") }) {
            guard known.contains(where: { $0.hasSuffix(String(found.line.split(separator: " ")[2])) }) else {
                throw ClientError("本机记录的 \(label) 主机密钥与配对码对应的不同。请确认对方电脑是否重装过系统，核对后在 ~/.ssh/known_hosts 删除旧记录再配对。")
            }
            return
        }
        let fm = FileManager.default
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !fm.fileExists(atPath: file.path) { fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        let handle = try FileHandle(forWritingTo: file)
        defer { try? handle.close() }
        try handle.seekToEnd()
        try handle.write(contentsOf: Data((found.line + "\n").utf8))
    }

    /// Pairs with one SSH password login: identify the system, install the same restricted key the
    /// manual command would, then prove that the key alone signs in. The password lives only in this call.
    static func install(_ p: DesktopProfile, password: String, progress: (String) -> Void) async throws -> DesktopHost {
        guard !password.isEmpty else { throw ClientError("请输入对方账户的登录密码。") }
        progress("正在用密码登录并识别系统…")
        try await installKey(p, password: password, progress: progress)
        progress("正在验证免密登录…")
        return try await verify(p)
    }

    /// One click: if this Mac already signs in to that computer with its usual SSH key or agent and the
    /// host is already trusted, pair without asking anything. Returns nil when that is not possible.
    static func pairWithExistingKeys(_ p: DesktopProfile, progress: (String) -> Void) async -> DesktopHost? {
        // Checks and renders never reach the user's computers.
        guard DesktopThumbnails.live, (try? p.sshOptions()) != nil else { return nil }
        let label = p.sshPort == 22 ? p.host.lowercased() : "[\(p.host.lowercased())]:\(p.sshPort)"
        let known = (try? await tool("/usr/bin/ssh-keygen", ["-F", label])) ?? ""
        guard known.split(whereSeparator: \.isNewline).contains(where: { !$0.hasPrefix("#") }) else { return nil }
        progress("正在用这台 Mac 已有的 SSH 密钥配对…")
        do {
            try await DesktopSSHMode.$personal.withValue(true) {
                try await installKey(p, password: nil, progress: progress)
            }
            progress("正在验证免密登录…")
            return try await verify(p)
        } catch { return nil }
    }

    private static func installKey(_ p: DesktopProfile, password: String?, progress: (String) -> Void) async throws {
        let found = try await DesktopSSH.inspect(p, password: password, interactive: password != nil)
        let os: DesktopOS
        switch found.system {
        case .mac: os = .mac
        case .linux: os = .linux
        case .windows: os = .windows
        case .unknown: throw ClientError("已登录，但无法识别对方系统。请改用「请对方运行命令」。")
        }
        try Task.checkCancellation()
        progress("正在为这台 Mac 安装专用密钥（\(os.rawValue)）…")
        let key = try await key(for: p)
        let script = DesktopPairing.command(for: os, key: key, vncPort: p.vncPort)
        let result = try await DesktopSSH.run(p, DesktopPairing.runner(for: os), password: password,
                                              interactive: password != nil, limit: 65536, input: Data(script.utf8))
        try DesktopPairing.installed(result.output).get()
        try Task.checkCancellation()
    }

    /// Signs in with the pairing key alone and identifies the system.
    static func verify(_ p: DesktopProfile) async throws -> DesktopHost {
        do { return try await DesktopSSH.inspect(p, password: nil, interactive: false) }
        catch {
            let text = error.localizedDescription
            if text.contains("SSH 登录失败") || text.contains("Permission denied") {
                throw ClientError("对方电脑还没有接受这台 Mac 的密钥。请确认对方完整运行了命令并看到配对码。")
            }
            throw error
        }
    }

    static func unpair(_ p: DesktopProfile) async -> Bool {
        let removed = (try? await DesktopSSH.run(p, "myteam-unpair", password: nil))?.output.contains("MYTEAM-UNPAIRED") == true
        let url = keyURL(p)
        DesktopVault.forget(p)
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: url.appendingPathExtension("pub"))
        return removed
    }

    /// Older paired hosts may only implement streaming. Decode one frame without taking control.
    static func card(_ p: DesktopProfile, keyPath: String) async -> DesktopPairing.Thumbnail {
        let first = await thumbnail(p, keyPath: keyPath)
        guard !Task.isCancelled, first == .invalid || first == .noComponent,
              isPaired(p), p.os != .mac else { return first }
        let live = DesktopSession()
        defer { live.disconnect() }
        live.reconnect(p, mode: .automatic, localPointer: false, viewer: true)
        for _ in 0..<160 {
            if Task.isCancelled { return .offline }
            if let frame = live.latestVideo.map(DesktopImage.video) ?? live.frame {
                guard isPaired(p), let data = await Task.detached(priority: .utility, operation: {
                    try? PhoneDesktop.thumbnail(frame)
                }).value else { return .invalid }
                return .image(data)
            }
            if !live.connecting { return live.error == nil ? first : .offline }
            try? await Task.sleep(for: .milliseconds(90))
        }
        return .offline
    }

    /// One low-resolution frame. Output is read while SSH runs so large frames cannot fill the pipe.
    nonisolated static func thumbnail(_ p: DesktopProfile, keyPath: String) async -> DesktopPairing.Thumbnail {
        guard let options = try? p.sshOptions() else { return .invalid }
        let process = Process(), stdout = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        process.arguments = ["-o", "BatchMode=yes", "-o", "PreferredAuthentications=publickey", "-o", "IdentitiesOnly=yes",
                             "-o", "IdentityAgent=none", "-i", keyPath] + options + [p.host, "myteam-thumb"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        var env = ProcessInfo.processInfo.environment
        env["LC_ALL"] = "C"
        env["SSH_ASKPASS"] = nil
        process.environment = env
        do { try process.run() } catch { return .offline }
        let reader = stdout.fileHandleForReading
        let collect = Task.detached { () -> Data in
            var data = Data()
            while let chunk = try? reader.read(upToCount: 65536), !chunk.isEmpty {
                data.append(chunk)
                if data.count > 1_200_000 { break }
            }
            return data
        }
        let deadline = ContinuousClock.now + .seconds(12)
        while process.isRunning {
            if Task.isCancelled || ContinuousClock.now >= deadline { process.terminate(); break }
            try? await Task.sleep(for: .milliseconds(80))
        }
        let data = await collect.value
        if Task.isCancelled { return .offline }
        guard process.terminationReason == .exit else { return .offline }
        let result = DesktopPairing.thumbnail(data)
        return result == .invalid && process.terminationStatus == 255 ? .offline : result
    }

    private static func tool(_ path: String, _ args: [String]) async throws -> String {
        try await Task.detached {
            let process = Process(), out = Pipe()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = args
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = out
            process.standardError = FileHandle.nullDevice
            try process.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data.prefix(65536), as: UTF8.self)
        }.value
    }
}
