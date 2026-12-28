import Foundation
import CryptoKit
import MyteamCore
import MyteamDesktop

enum DesktopTransport: String, CaseIterable {
    case automatic = "自动", video = "极速 · GPU", fast = "VNC 流畅", compact = "节省带宽"

    static func load(_ profile: DesktopProfile, defaults: UserDefaults = .standard) -> Self {
        // Legacy "video" records an attempt, even if it failed. Re-evaluate old hosts.
        if let saved = defaults.string(forKey: "myteam.desktop.transport." + DesktopKeychain.account(profile)),
           let choice = Self(rawValue: saved) { return choice }
        return defaults.string(forKey: "myteam.desktop.mode." + profile.id.uuidString) == "compact" ? .compact : .automatic
    }

    func save(_ profile: DesktopProfile) {
        UserDefaults.standard.set(rawValue, forKey: "myteam.desktop.transport." + DesktopKeychain.account(profile))
    }
}

struct DesktopHost: Equatable, Sendable {
    enum System: String { case linux = "Linux", mac = "macOS", windows = "Windows", unknown = "未识别系统" }
    let system: System
    var videoReady = false
    var linux: LinuxReadiness?
    /// Windows only: what the SSH check learned about TightVNC. Kept in memory, never saved.
    var tight: TightVNC?

    enum TightVNC: Equatable, Sendable {
        case password(String), missing, noPassword, noAuth
        case loopbackBlocked(String?)
    }

    static func identify(_ output: String) -> Self {
        let lines = output.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        var host: Self
        switch lines.last {
        case "Linux": return Self(system: .linux)
        case "Darwin": return Self(system: .mac)
        case "Myteam-Windows-GPU": host = Self(system: .windows, videoReady: true)
        case "Myteam-Windows": host = Self(system: .windows)
        default: return Self(system: .unknown)
        }
        let vnc = lines.last { $0.hasPrefix("MYTEAM-VNC ") }.map { String($0.dropFirst(11)) }
        let loop = lines.last { $0.hasPrefix("MYTEAM-LOOP ") }.map { String($0.dropFirst(12)) }
        let secret = vnc.flatMap { $0.count == 16 ? MyteamDesktop.TightVNCPassword.reveal(hex: $0) : nil }
        switch vnc {
        case nil: host.tight = nil
        case "missing": host.tight = .missing
        case "open": host.tight = .noAuth
        default: host.tight = loop == "blocked" ? .loopbackBlocked(secret) : secret.map { .password($0) } ?? .noPassword
        }
        return host
    }

    func resolve(_ mode: DesktopTransport, port: Int) -> DesktopTransport {
        if mode == .compact || mode == .fast { return mode }
        if system == .linux { return linux == .ready || linux == .paired ? .video : .fast }
        guard port == 5900, system != .mac else { return .fast }
        return mode == .video || (system == .windows && videoReady) ? .video : .fast
    }

    func unavailable(_ port: Int) -> String {
        let help = switch system {
        case .linux: "请确认 Linux 已有桌面会话，且 VNC 服务开启标准密码认证。"
        case .mac: "请检查 Mac 的屏幕共享和 VNC 查看器密码。"
        case .windows: "请检查 Windows 上的 VNC 服务。"
        case .unknown: "请核对远端 VNC 服务与端口。"
        }
        return "SSH 已连通，但远端 127.0.0.1:\(port) 无法连接。\(help)"
    }
}

enum DesktopSSHMode {
    /// Set only while trying to pair with the keys this Mac already uses for SSH.
    @TaskLocal static var personal = false
}

/// One-shot authenticated OS check. No arbitrary user strings go into remote commands.
@MainActor enum DesktopSSH {
    /// Windows check: reports the GPU host, reads TightVNC's stored password and, when the SSH account may,
    /// allows loopback connections, which the SSH tunnel needs. Fixed script, no user strings.
    static let windowsScript = #"""
    $ErrorActionPreference = 'SilentlyContinue'
    $k = $null
    foreach ($p in 'HKLM:\SOFTWARE\TightVNC\Server', 'HKCU:\SOFTWARE\TightVNC\Server') { if (Test-Path $p) { $k = $p; break } }
    if ($k) {
      $r = Get-ItemProperty -Path $k
      $loop = 'ok'
      if ($r.AllowLoopback -ne 1) {
        try { Set-ItemProperty -Path $k -Name AllowLoopback -Value 1 -Type DWord -ErrorAction Stop; $loop = 'fixed' } catch { $loop = 'blocked' }
      }
      if ($loop -eq 'fixed') {
        $t = Join-Path $env:ProgramFiles 'TightVNC\tvnserver.exe'
        if ($k -like 'HKLM*') {
          if (Test-Path $t) { & $t -controlservice -reload | Out-Null } else { Restart-Service tvnserver }
        } elseif (Test-Path $t) { & $t -controlapp -reload | Out-Null }
      }
      'MYTEAM-LOOP ' + $loop
      if ($r.UseVncAuthentication -eq 0) { 'MYTEAM-VNC open' }
      elseif ($r.Password) { 'MYTEAM-VNC ' + (($r.Password | ForEach-Object { $_.ToString('x2') }) -join '') }
      else { 'MYTEAM-VNC none' }
    } else { 'MYTEAM-VNC missing' }
    if (Get-Process -Name MyteamVideoHost | Where-Object { Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort 5901 -State Listen -OwningProcess $_.Id }) { 'Myteam-Windows-GPU' } else { 'Myteam-Windows' }
    """#
    static let windows: String = {
        let utf16 = windowsScript.utf16.flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] }
        return "powershell.exe -NoLogo -NoProfile -NonInteractive -EncodedCommand " + Data(utf16).base64EncodedString()
    }()
    static func inspect(_ p: DesktopProfile, password: String?, interactive: Bool, viewer: Bool = false) async throws -> DesktopHost {
        let unix = try await run(p, "uname -s", password: password, interactive: interactive)
        var host = DesktopHost.identify(unix.output)
        if host.system == .linux {
            do { host.linux = try await linuxStatus(p, password: password) }
            catch { try Task.checkCancellation(); host.linux = .failed }
            return host
        }
        if host.system == .mac { return host }
        // A phone viewer never configures the VNC service. Use the saved Mac login only.
        if viewer {
            if host.system == .windows { return host }
            let probe = "powershell.exe -NoLogo -NoProfile -NonInteractive -Command \"if (Get-NetTCPConnection -LocalAddress 127.0.0.1 -LocalPort 5901 -State Listen -ErrorAction SilentlyContinue) { 'Myteam-Windows-GPU' } else { 'Myteam-Windows' }\""
            let result = try await run(p, probe, password: password, interactive: false)
            return DesktopHost.identify(result.output)
        }
        let win = try await run(p, windows, password: password, interactive: interactive)
        return DesktopHost.identify(win.output)
    }

    static func linuxStatus(_ p: DesktopProfile, password: String?) async throws -> LinuxReadiness {
        let package = try LinuxDesktopPackage()
        let paired = password == nil && hasOwnerKey(p) && !DesktopSSHMode.personal
        let command = paired ? "myteam-check " + package.digest : package.command(install: false)
        let result = try await run(p, command, password: password)
        // 0.26.51 uses the same authenticated video protocol but predates card thumbnails.
        if paired, result.ok, LinuxReadiness.response(result.output) == .restricted {
            let previous = try await run(p, "myteam-check 9a66bdd8f8c534ca79b6965bedfc8b11c2a752f868856793f67f0c5e2cc1b726", password: nil)
            return previous.ok ? LinuxReadiness.response(previous.output) : .failed
        }
        return result.ok ? LinuxReadiness.response(result.output) : .failed
    }

    static func key(_ p: DesktopProfile) -> URL { DesktopKeychain.keyFile(p) }

    static func hasOwnerKey(_ p: DesktopProfile) -> Bool {
        FileManager.default.fileExists(atPath: key(p).appendingPathExtension("owner").path)
    }

    static func authentication(_ p: DesktopProfile, password: String?) -> [String] {
        if password != nil { return ["-o", "PreferredAuthentications=password"] }
        if DesktopSSHMode.personal {
            // One-click pairing: this Mac's existing keys or agent, never a prompt.
            return ["-o", "BatchMode=yes", "-o", "PreferredAuthentications=publickey", "-o", "PasswordAuthentication=no"]
        }
        if hasOwnerKey(p) {
            // A paired computer is already trusted. BatchMode keeps SSH from opening any window.
            return ["-o", "BatchMode=yes", "-o", "PreferredAuthentications=publickey", "-o", "IdentitiesOnly=yes",
                    "-o", "IdentityAgent=none",
                    "-i", key(p).appendingPathExtension("owner").path]
        }
        var args = ["-o", "PasswordAuthentication=no"]
        let path = key(p).path
        if FileManager.default.fileExists(atPath: path) {
            args += ["-o", "IdentitiesOnly=yes", "-i", path]
        }
        return args
    }

    static func start(_ process: Process, profile p: DesktopProfile, password: String?,
                      interactive: Bool = false) throws -> DispatchSourceRead? {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        var env = ProcessInfo.processInfo.environment
        env["SSH_ASKPASS"] = Bundle.main.executablePath
        env["SSH_ASKPASS_REQUIRE"] = "force"
        env["MYTEAM_DESKTOP_LOGIN"] = "\(p.user)@\(p.host.lowercased())"
        env["MYTEAM_DESKTOP_TRUST"] = interactive ? String(p.sshPort) : nil
        let endpoint = try password.map { _ in try DesktopAskpass.listen() }
        env[DesktopAskpass.variable] = endpoint?.path
        env["LC_ALL"] = "C"
        process.environment = env
        do { try process.run() } catch {
            if let endpoint { close(endpoint.socket); unlink(endpoint.path) }
            throw error
        }
        if let endpoint, let password {
            return DesktopAskpass.serve(endpoint, ssh: process.processIdentifier, password: password)
        }
        return nil
    }

    static func run(_ p: DesktopProfile, _ command: String, password: String?,
                    interactive: Bool = false, limit: Int = 4096, input: Data? = nil) async throws -> (ok: Bool, output: String) {
        try Task.checkCancellation()
        var opts = try p.sshOptions()
        if let password {
            try DesktopCredentials.validateSSH(password)
        } else if !interactive { opts += ["-o", "BatchMode=yes"] }
        if interactive {
            opts = opts.map { $0 == "StrictHostKeyChecking=yes" ? "StrictHostKeyChecking=ask" : $0 }
        }
        let process = Process(), stdout = Pipe(), stderr = Pipe()
        process.arguments = authentication(p, password: password) + opts + [p.host, command]
        let feed = input.map { _ in Pipe() }
        process.standardInput = feed ?? FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        let source = try start(process, profile: p, password: password, interactive: interactive)
        if let feed, let input {
            // A script on stdin avoids command-line length limits and shell quoting on the remote side.
            let writer = feed.fileHandleForWriting
            _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
            Task.detached {
                try? writer.write(contentsOf: input)
                try? writer.close()
            }
        }
        defer {
            source?.cancel()
            if process.isRunning { process.terminate() }
        }
        let deadline = ContinuousClock.now + .seconds(interactive ? 75 : 16)
        while process.isRunning {
            if ContinuousClock.now >= deadline { throw ClientError("SSH 检查超时，请检查网络或重新验证。") }
            try await Task.sleep(for: .milliseconds(50))
        }
        try Task.checkCancellation()
        let details = String(decoding: try stderr.fileHandleForReading.read(upToCount: 8192) ?? Data(), as: UTF8.self)
        if process.terminationStatus == 255 || process.terminationReason != .exit {
            throw ClientError(DesktopSession.explain(details, fallback: "SSH 连接中断，请核对主机和登录方式。"))
        }
        let bytes = try stdout.fileHandleForReading.read(upToCount: limit + 1) ?? Data()
        return (process.terminationStatus == 0, bytes.count > limit ? "" : String(decoding: bytes, as: UTF8.self))
    }

    // The key is unique to one Mac profile and endpoint. It cannot run arbitrary shell commands.
    static func installCommand(publicKey: String, port: Int, linux: Bool, owner: Bool = false) throws -> String {
        let parts = publicKey.split(whereSeparator: \.isWhitespace)
        guard (1...65535).contains(port), parts.count >= 2, parts[0] == "ssh-ed25519",
              let data = Data(base64Encoded: String(parts[1])), data.count == 51,
              data.base64EncodedString() == parts[1] else { throw ClientError("专用 SSH 公钥格式错误。") }
        let entry: String, grant: String
        if owner {
            guard linux else { throw ClientError("仅支持 Linux 高速组件配对。") }
            let id = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
            entry = #"restrict,command="exec /usr/bin/python3 -I \"$HOME/.local/share/myteam-desktop/host.py\" --paired \#(id)" ssh-ed25519 \#(parts[1]) Myteam-Desktop-Owner"#
            grant = """
            cd "$HOME"
            base=$(pwd -P)
            cd .local/share/myteam-desktop
            test "$(pwd -P)" = "$base/.local/share/myteam-desktop"
            test -f host.py && test ! -L host.py || exit 1
            if ! test -e paired-\(id); then (set -C; : > paired-\(id)); fi
            """
        } else {
            let forced = (linux ? LinuxDesktopPackage.limitedCommand : "uname -s").replacingOccurrences(of: "\"", with: "\\\"")
            entry = #"restrict,port-forwarding,permitopen="127.0.0.1:\#(port)",command="\#(forced)" ssh-ed25519 \#(parts[1]) Myteam-Desktop"#
            grant = ""
        }
        return """
        set -eu
        umask 077
        cd "$HOME"
        test ! -L .ssh
        mkdir -p .ssh
        cd .ssh
        test ! -L authorized_keys
        if test -e authorized_keys; then
          test -f authorized_keys
          if grep -Fq '\(parts[1])' authorized_keys; then
            grep -Fqx '\(entry)' authorized_keys || exit 1
            \(grant)
            exit 0
          fi
        fi
        printf '\\n%s\\n' '\(entry)' >> authorized_keys
        \(grant)
        """
    }

    static func pair(_ p: DesktopProfile, system: DesktopHost.System, password: String, owner: Bool = false) async throws {
        guard system == .linux || system == .mac else { throw ClientError("当前系统请使用钥匙串。") }
        if owner {
            guard system == .linux, !password.isEmpty, try await linuxStatus(p, password: password) == .ready else {
                throw ClientError("请先用 SSH 密码登录并确认 Linux 高速组件已就绪。")
            }
        }
        _ = try p.sshOptions()
        let url = owner ? key(p).appendingPathExtension("owner") : key(p)
        let pub = try await publicKey(at: url)
        let command = try installCommand(publicKey: pub, port: p.vncPort, linux: system == .linux, owner: owner)
        let result = try await run(p, command, password: password)
        guard result.ok else { throw ClientError("未能追加受限公钥，请检查远端账户的 SSH 目录权限。") }
        let check = try await run(p, "uname -s", password: nil)
        guard check.ok, DesktopHost.identify(check.output).system == system else {
            throw ClientError("公钥已提交，但未通过免密验证。仍可用密码连接。")
        }
        if owner, try await linuxStatus(p, password: nil) != .paired {
            throw ClientError("直连授权未能验证，请检查远端组件或授权状态。")
        }
    }

    /// Creates the per-computer key once. The private key never leaves this Mac.
    static func publicKey(at url: URL) async throws -> String {
        let directory = url.deletingLastPathComponent()
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard directory.resolvingSymlinksInPath().path == directory.path,
              url.resolvingSymlinksInPath().path == url.path else { throw ClientError("专用密钥目录异常。") }
        if !fm.fileExists(atPath: url.path) {
            let generator = Process()
            generator.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
            generator.arguments = ["-q", "-t", "ed25519", "-N", "", "-C", "Myteam-Desktop", "-f", url.path]
            generator.standardInput = FileHandle.nullDevice
            generator.standardOutput = FileHandle.nullDevice
            generator.standardError = FileHandle.nullDevice
            try generator.run()
            while generator.isRunning { try await Task.sleep(for: .milliseconds(40)) }
            guard generator.terminationStatus == 0 else { throw ClientError("未能生成专用密钥。") }
        }
        return try String(contentsOf: url.appendingPathExtension("pub"), encoding: .utf8)
    }
}
