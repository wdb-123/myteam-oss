import Foundation
import Security
import MyteamCore

/// The key that opens the passwords. It is never in the database, a file, a prompt or a log.
package enum VaultKeys {
    @TaskLocal private static var service = "Myteam 设备密码"
    private static var item: [CFString: Any] { item("vault") }
    private static func item(_ account: String) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account] }

    /// Stores, replaces and removes an entry of its own.
    package static func check() -> Bool {
        $service.withValue("Myteam 检查 \(UUID())") {
            defer { for account in accounts() { SecItemDelete(item(account) as CFDictionary) } }
            let one = VaultKey(), two = VaultKey()
            do {
                guard try read() == nil else { return false }
                try save(one)
                guard try read()?.data == one.data else { return false }
                try save(two)
                guard try read()?.data == two.data, accounts() == ["vault"] else { return false }
                // Another team's key comes in; this one stays findable.
                try replace(with: one)
                try replace(with: one)
                return try read()?.data == one.data && accounts().count == 2 && older { $0.data == two.data } != nil && older { $0.data == one.data } == nil
            } catch { print(error.localizedDescription); return false }
        }
    }

    /// Nil when there is none. macOS may ask the user first, so call it away from the main thread.
    static func read() throws -> VaultKey? { try read("vault") }
    private static func read(_ account: String) throws -> VaultKey? {
        var query = item(account), found: CFTypeRef?
        query[kSecReturnData] = true
        let status = SecItemCopyMatching(query as CFDictionary, &found)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = found as? Data else { throw ClientError("没有得到钥匙串的允许，密码暂时打不开。再点一次，并在系统窗口里选「始终允许」。") }
        return try VaultKey(data: data)
    }

    /// Names only, so macOS has nothing to ask about.
    private static func accounts() -> [String] {
        var found: CFTypeRef?
        let query = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true] as [CFString: Any]
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let items = found as? [[CFString: Any]] else { return [] }
        return items.compactMap { $0[kSecAttrAccount] as? String }.sorted()
    }
    static var exists: Bool { accounts().contains("vault") }

    /// A key this Mac used before another team was brought here.
    static func older(_ fits: (VaultKey) throws -> Bool) rethrows -> VaultKey? {
        for account in accounts() where account != "vault" {
            if let key = try? read(account), try fits(key) { return key }
        }
        return nil
    }

    /// The key in use is set aside first: the team it belongs to is still on this Mac.
    static func replace(with key: VaultKey) throws {
        if let now = try read(), now.data != key.data { try save(now, as: "vault-\(UUID())") }
        try save(key)
    }

    static func save(_ key: VaultKey) throws { try save(key, as: "vault") }
    private static func save(_ key: VaultKey, as account: String) throws {
        var query = item(account)
        query[kSecValueData] = key.data
        query[kSecAttrLabel] = "Myteam 设备密码"
        query[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem { status = SecItemUpdate(item(account) as CFDictionary, [kSecValueData: key.data] as CFDictionary) }
        guard status == errSecSuccess else { throw ClientError("钥匙串没有保存成功（\(status)）。") }
    }
}
