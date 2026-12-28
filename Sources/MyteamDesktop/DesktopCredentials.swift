import Foundation
import Security
import CryptoKit
import MyteamCore

/// Both secrets belong to one endpoint and one local Keychain item. Never encode
/// them in DesktopProfile, defaults, workspace events, or the SSH environment.
package struct DesktopCredentials: Codable, Equatable, Sendable {
    package var vnc: String
    package var ssh: String? // nil means public key only

    package var linuxVideo: Bool?

    package init(vnc: String, ssh: String?, linuxVideo: Bool? = nil) {
        self.vnc = vnc
        self.ssh = ssh
        self.linuxVideo = linuxVideo
    }

    package func validate() throws {
        if linuxVideo == true {
            guard vnc.isEmpty else { throw ClientError("Linux 高速连接不使用 VNC 密码。") }
            try Self.validateSSH(ssh)
            return
        }
        guard (1...8).contains(vnc.utf8.count), vnc.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw ClientError("请输入 1–8 位可打印 ASCII 字符的 VNC 密码。")
        }
        try Self.validateSSH(ssh)
    }

    package static func validateSSH(_ ssh: String?) throws {
        if let ssh, ssh.isEmpty || ssh.utf8.count > 1022 || ssh.contains(where: { $0.isNewline || $0 == "\0" }) {
            throw ClientError("请检查 SSH 密码，或选择 SSH 密钥登录。")
        }
    }
}

// The login keychain can block in SecurityAgent even after the user leaves the
// panel. Stop waiting without accepting a late secret or stacking more prompts.
package actor DesktopKeychainReader {
    package static let shared = DesktopKeychainReader()
    package init() {}
    private var busy = false

    package func read<T: Sendable>(timeout: Duration = .seconds(40),
                           _ operation: @escaping @Sendable () throws -> T) async throws -> T {
        try Task.checkCancellation()
        guard !busy else { throw ClientError("上一次钥匙串请求仍在等待系统处理，请先手动输入。") }
        busy = true
        let (stream, reply) = AsyncThrowingStream<T, Error>.makeStream()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try operation() }
            Task { await self.complete(result, reply) }
        }
        let timer = Task {
            try await Task.sleep(for: timeout)
            reply.finish(throwing: ClientError("等待 Mac 钥匙串超时，已停止本次连接。可以手动输入，稍后返回的授权不会触发连接。"))
        }
        defer { timer.cancel(); reply.finish() }
        for try await value in stream {
            try Task.checkCancellation()
            return value
        }
        throw CancellationError()
    }

    private func complete<T: Sendable>(_ result: Result<T, Error>, _ reply: AsyncThrowingStream<T, Error>.Continuation) {
        busy = false
        reply.yield(with: result)
        reply.finish()
    }
}

package actor DesktopKeychain {
    package static let shared = DesktopKeychain()

    package nonisolated static func account(_ p: DesktopProfile) -> String {
        "\(p.id.uuidString)/\(p.user)@\(p.host.lowercased()):\(p.sshPort)/\(p.vncPort)"
    }

    /// Per-computer pairing key path; the VNC vault file and the owner key sit next to it.
    package nonisolated static func keyFile(_ p: DesktopProfile) -> URL {
        let folder = URL.applicationSupportDirectory.appendingPathComponent("Myteam Desktop Keys", isDirectory: true)
        let hash = SHA256.hash(data: Data(account(p).utf8)).map { String(format: "%02x", $0) }.joined()
        return folder.appendingPathComponent(hash)
    }

    private nonisolated func item(_ p: DesktopProfile) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "local.myteam.staff.desktop.v1",
         kSecAttrAccount: Self.account(p), kSecAttrSynchronizable: false]
    }

    /// Attributes only: macOS does not ask for approval to see that an item exists.
    package func has(_ p: DesktopProfile) -> Bool {
        var query = item(p)
        query[kSecUseAuthenticationUI] = kSecUseAuthenticationUIFail
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    // Local lookup only, after a strict SSH login. Don't merge profiles or replace saved items.
    package nonisolated static func singleHostKey(_ listing: String) -> String? {
        let rows = listing.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("#") }
        guard rows.count == 1 else { return nil }
        let parts = rows[0].split(whereSeparator: \.isWhitespace)
        guard parts.count == 3, parts[1] == "ED25519", parts[2].hasPrefix("SHA256:"),
              parts[2].count == 50 else { return nil }
        return String(parts[2])
    }

    private func knownKey(_ p: DesktopProfile) -> String? {
        guard (try? p.sshOptions()) != nil else { return nil }
        let target = p.sshPort == 22 ? p.host.lowercased() : "[\(p.host.lowercased())]:\(p.sshPort)"
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ssh-keygen")
        process.arguments = ["-F", target, "-l", "-E", "sha256"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { return nil }
        return Self.singleHostKey(String(decoding: data, as: UTF8.self))
    }

    package nonisolated static func compatible(_ src: DesktopProfile, _ dst: DesktopProfile) -> Bool {
        src.id != dst.id && src.user == dst.user && src.sshPort == dst.sshPort &&
        src.vncPort == dst.vncPort && src.host.lowercased() != dst.host.lowercased()
    }

    package func matchingDesktop(_ p: DesktopProfile) -> DesktopProfile? {
        // Pairing replaces SSH password login, but the original Keychain item can
        // still hold this exact endpoint's VNC login. Prefer it to any LAN alias.
        if has(p) { return p }
        guard let data = UserDefaults.standard.data(forKey: "myteam.desktop.profiles.v1"),
              let all = try? JSONDecoder().decode([DesktopProfile].self, from: data),
              let key = knownKey(p) else { return nil }
        let matches = all.filter { Self.compatible($0, p) && has($0) && knownKey($0) == key }
        return matches.count == 1 ? matches.first : nil
    }

    package func desktopPassword(from src: DesktopProfile, for p: DesktopProfile) async throws -> String {
        guard matchingDesktop(p) == src, let login = try await load(src), login.linuxVideo != true,
              matchingDesktop(p) == src else {
            throw ClientError("未能核对同机凭据，请重新验证或输入桌面密码。")
        }
        return login.vnc
    }

    package func load(_ p: DesktopProfile) async throws -> DesktopCredentials? {
        try await DesktopKeychainReader.shared.read { try self.readItem(p) }
    }

    private nonisolated func readItem(_ p: DesktopProfile) throws -> DesktopCredentials? {
        var query = item(p), result: CFTypeRef?
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        if status == errSecUserCanceled || status == errSecAuthFailed || status == errSecInteractionNotAllowed {
            throw ClientError("Mac 钥匙串未授权。可手动输入，远端密码没有改变。")
        }
        guard status == errSecSuccess, let data = result as? Data,
              let login = try? JSONDecoder().decode(DesktopCredentials.self, from: data) else {
            throw ClientError("未能读取这台电脑的钥匙串，请授权后重试或手动输入。")
        }
        try login.validate()
        return login
    }

    package func save(_ login: DesktopCredentials, for p: DesktopProfile) throws {
        try login.validate()
        var query = item(p)
        let bytes = try JSONEncoder().encode(login)
        query[kSecValueData] = bytes
        query[kSecAttrLabel] = "Myteam 远程桌面 · \(p.user)@\(p.host)"
        var status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(item(p) as CFDictionary, [kSecValueData: bytes] as CFDictionary)
        }
        guard status == errSecSuccess else { throw ClientError("连接成功，但密码未能保存到本机钥匙串。") }
    }

    package func forget(_ p: DesktopProfile) throws {
        let status = SecItemDelete(item(p) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ClientError("未能删除本机钥匙串里的连接密码。")
        }
    }
}

/// The desktop (VNC) password of a paired computer, in a file only this user can read, next to the
/// pairing key it belongs with. No Keychain, so rebuilt or re-signed apps never ask for approval.
/// Anyone who can read this folder already holds the key that opens SSH to that computer.
@MainActor package enum DesktopVault {
    /// Checks point this at a temporary folder.
    package static var root: URL?

    package static func url(_ p: DesktopProfile) -> URL {
        let file = DesktopKeychain.keyFile(p).appendingPathExtension("vnc")
        return root.map { $0.appendingPathComponent(file.lastPathComponent) } ?? file
    }

    package static func load(_ p: DesktopProfile) -> String? {
        let file = url(p)
        guard file.resolvingSymlinksInPath().path == file.path,
              let attributes = try? FileManager.default.attributesOfItem(atPath: file.path),
              (attributes[.posixPermissions] as? Int ?? 0o777) & 0o077 == 0,
              let data = try? Data(contentsOf: file), (1...8).contains(data.count),
              data.allSatisfy({ (32...126).contains($0) }) else { return nil }
        return String(decoding: data, as: UTF8.self)
    }

    package static func save(_ vnc: String, for p: DesktopProfile) throws {
        try DesktopCredentials(vnc: vnc, ssh: nil).validate()
        let file = url(p), folder = file.deletingLastPathComponent(), fm = FileManager.default
        try fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard folder.resolvingSymlinksInPath().path == folder.path,
              file.resolvingSymlinksInPath().path == file.path else { throw ClientError("专用密钥目录异常。") }
        let temporary = folder.appendingPathComponent(".\(UUID().uuidString).tmp")
        guard fm.createFile(atPath: temporary.path, contents: Data(vnc.utf8), attributes: [.posixPermissions: 0o600]) else {
            throw ClientError("未能记住桌面密码。")
        }
        _ = try? fm.removeItem(at: file)
        try fm.moveItem(at: temporary, to: file)
    }

    package static func forget(_ p: DesktopProfile) { try? FileManager.default.removeItem(at: url(p)) }
}
