import Foundation
import MyteamCore

/// A per-connection, one-use Unix socket. The helper never looks up Keychain
/// entries by environment variables supplied by an arbitrary SSH client.
package enum DesktopAskpass {
    package static let variable = "MYTEAM_DESKTOP_SOCKET"

    package static func hostFingerprint(_ prompt: String) -> String? {
        guard prompt.hasPrefix("The authenticity of host "),
              prompt.contains("Are you sure you want to continue connecting"),
              let digest = prompt.firstMatch(of: /key fingerprint is (SHA256:[A-Za-z0-9+\/]{43})\./) else { return nil }
        return String(digest.1)
    }

    package static func matches(_ prompt: String, login: String) -> Bool {
        prompt.trimmingCharacters(in: .whitespaces) == "\(login)'s password:"
    }

    private static func address(_ path: String, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Int32) -> Int32 {
        var addr = sockaddr_un()
        let size = MemoryLayout<sockaddr_un>.size
        addr.sun_family = sa_family_t(AF_UNIX)
        addr.sun_len = UInt8(size)
        guard path.utf8.count < MemoryLayout.size(ofValue: addr.sun_path) else { return -1 }
        withUnsafeMutableBytes(of: &addr.sun_path) { $0.copyBytes(from: path.utf8) }
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, socklen_t(size)) }
        }
    }

    package static func listen() throws -> (socket: Int32, path: String) {
        let path = "/private/tmp/myteam-\(UUID().uuidString).sock"
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0, address(path, { bind(fd, $0, $1) }) == 0 else {
            if fd >= 0 { close(fd) }
            throw ClientError("无法创建本机 SSH 认证通道。")
        }
        guard chmod(path, 0o600) == 0, Darwin.listen(fd, 1) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else {
            close(fd)
            unlink(path)
            throw ClientError("本机 SSH 认证通道不可用。")
        }
        return (fd, path)
    }

    package static func serve(_ endpoint: (socket: Int32, path: String), ssh: pid_t, password: String) -> DispatchSourceRead {
        let fd = endpoint.socket
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setCancelHandler { close(fd); unlink(endpoint.path) }
        source.setEventHandler { [weak source] in
            let peer = accept(fd, nil, nil)
            guard peer >= 0 else { return }
            defer { close(peer) }
            var pid: pid_t = 0, length = socklen_t(MemoryLayout<pid_t>.size)
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard getsockopt(peer, SOL_LOCAL, LOCAL_PEERPID, &pid, &length) == 0,
                  proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size,
                  info.pbi_ppid == ssh else { return }
            source?.cancel()
            _ = fcntl(peer, F_SETNOSIGPIPE, 1)
            try? FileHandle(fileDescriptor: peer, closeOnDealloc: false).write(contentsOf: Data((password + "\n").utf8))
        }
        source.resume()
        return source
    }

    package static func receive(_ path: String) -> Data? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard address(path, { Darwin.connect(fd, $0, $1) }) == 0,
              let bytes = try? FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd(),
              bytes.last == 10 else { return nil }
        return bytes
    }
}
