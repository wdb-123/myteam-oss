import Foundation
import Security
import MyteamCore

/// Both secrets belong to one endpoint and one local Keychain item. Never encode
/// them in DesktopProfile, defaults, workspace events, or the SSH environment.
struct DesktopCredentials: Codable, Equatable, Sendable {
    var vnc: String
    var ssh: String? // nil means public key only

    func validate() throws {
        guard (1...8).contains(vnc.utf8.count), vnc.utf8.allSatisfy({ (32...126).contains($0) }) else {
            throw ClientError("请输入 1–8 位可打印 ASCII 字符的 VNC 密码。")
        }
        if let ssh, ssh.isEmpty || ssh.utf8.count > 1022 || ssh.contains(where: { $0.isNewline || $0 == "\0" }) {
            throw ClientError("请检查 SSH 密码，或选择 SSH 密钥登录。")
        }
    }
}

actor DesktopKeychain {
    static let shared = DesktopKeychain()

    nonisolated static func account(_ p: DesktopProfile) -> String {
        "\(p.id.uuidString)/\(p.user)@\(p.host.lowercased()):\(p.sshPort)/\(p.vncPort)"
    }

    private func item(_ p: DesktopProfile) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "local.myteam.staff.desktop.v1",
         kSecAttrAccount: Self.account(p), kSecAttrSynchronizable: false]
    }

    func has(_ p: DesktopProfile) -> Bool {
        SecItemCopyMatching(item(p) as CFDictionary, nil) == errSecSuccess
    }

    func load(_ p: DesktopProfile) throws -> DesktopCredentials? {
        var query = item(p), result: CFTypeRef?
        query[kSecReturnData] = true
        query[kSecMatchLimit] = kSecMatchLimitOne
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data,
              let login = try? JSONDecoder().decode(DesktopCredentials.self, from: data) else {
            throw ClientError("未能读取这台电脑的钥匙串，请授权后重试或手动输入。")
        }
        try login.validate()
        return login
    }

    func save(_ login: DesktopCredentials, for p: DesktopProfile) throws {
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

    func forget(_ p: DesktopProfile) throws {
        let status = SecItemDelete(item(p) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ClientError("未能删除本机钥匙串里的连接密码。")
        }
    }
}
