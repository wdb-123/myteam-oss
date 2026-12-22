import Security
import Foundation
import MyteamCore

/// Keys stay in the macOS keychain. They are not in the database, backups, prompts or logs.
enum SourceKeys {
    private static func item(_ source: CollectRequest.Source) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "Myteam 信息来源", kSecAttrAccount: source.rawValue]
    }

    /// Asks only whether it exists, so macOS does not prompt.
    static func has(_ source: CollectRequest.Source) -> Bool { SecItemCopyMatching(item(source) as CFDictionary, nil) == errSecSuccess }

    static func read(_ source: CollectRequest.Source) -> String? {
        var query = item(source), found: CFTypeRef?
        query[kSecReturnData] = true
        guard SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess, let data = found as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func save(_ key: String, for source: CollectRequest.Source) throws {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (8...500).contains(key.count), key.unicodeScalars.allSatisfy({ $0.isASCII && $0.value > 32 }) else { throw ClientError("密钥格式不对，请完整复制，不含空格。") }
        remove(source)
        var query = item(source)
        query[kSecValueData] = Data(key.utf8)
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw ClientError("钥匙串没有保存成功（\(status)）。") }
    }

    static func remove(_ source: CollectRequest.Source) { SecItemDelete(item(source) as CFDictionary) }
}
