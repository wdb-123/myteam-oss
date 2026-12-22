import Foundation
import Security
import LocalAuthentication
import MyteamCore

/// Synchronous only at the Security framework boundary. The application uses StudioKeys.
package protocol StudioKeyStorage: Sendable {
    func has(_ provider: Publisher) -> Bool
    func load(_ provider: Publisher, interactive: Bool) throws -> PublishingAccount
    func save(_ provider: Publisher, _ entry: PublishingAccount, replace: Bool) throws
    func remove(_ provider: Publisher) throws
}

private struct StudioKeychain: StudioKeyStorage {
    private let service: String
    init(testID: UUID? = nil) {
        service = "local.myteam.staff.distribution" + (testID.map { ".test." + $0.uuidString } ?? "")
    }
    private func item(_ provider: Publisher) -> [CFString:Any] {
        [kSecClass:kSecClassGenericPassword, kSecAttrService:service,kSecAttrSynchronizable:false, kSecAttrAccount:provider.rawValue]
    }
    func has(_ p: Publisher) -> Bool { SecItemCopyMatching(item(p) as CFDictionary,nil) == errSecSuccess }
    func load(_ p: Publisher, interactive: Bool) throws -> PublishingAccount {
        var request = item(p), result: CFTypeRef?
        request[kSecReturnData] = true
        if !interactive {
            let context = LAContext()
            context.interactionNotAllowed = true
            request[kSecUseAuthenticationContext] = context
        }
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            if !interactive {
                throw ClientError("无法自动读取钥匙串，请在「平台账号」点「刷新」并允许访问。")
            }
            throw ClientError("请先连接 \(p.rawValue) 并允许访问钥匙串。")
        }
        let account = try JSONDecoder().decode(PublishingAccount.self, from:data)
        return try account.validated()
    }
    func save(_ p: Publisher, _ entry: PublishingAccount, replace: Bool = true) throws {
        let data = try JSONEncoder().encode(entry)
        var query = item(p)
        query[kSecValueData] = data
        query[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        var status = SecItemAdd(query as CFDictionary,nil)
        if replace && status == errSecDuplicateItem {
            status = SecItemUpdate(item(p) as CFDictionary, [kSecValueData:data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw ClientError("钥匙串保存失败，请核对已有授权和访问权限。") }
        guard try load(p, interactive: true) == entry else { throw ClientError("钥匙串回读不一致，请重新连接。") }
    }
    func remove(_ p: Publisher) throws {
        let status = SecItemDelete(item(p) as CFDictionary)
        guard [errSecSuccess,errSecItemNotFound].contains(status) else { throw ClientError("移除失败。") }
    }
}

/// Keychain calls can wait on macOS for an arbitrary time. Keep them off both
/// the main actor and Swift's cooperative pool. Serialize writes and read-back
/// for each provider without making other providers wait on a password prompt.
package struct StudioKeys: Sendable {
    package static let shared = StudioKeys()
    private static let queues = Dictionary(uniqueKeysWithValues: Publisher.allCases.map {
        ($0, DispatchQueue(label: "local.myteam.staff.distribution." + $0.rawValue, qos: .userInitiated))
    })
    private let storage: any StudioKeyStorage

    package init(testID: UUID? = nil) { storage = StudioKeychain(testID: testID) }
    package init(storage: any StudioKeyStorage) { self.storage = storage }

    private func perform<T: Sendable>(_ provider: Publisher,
                                      _ action: @escaping @Sendable (any StudioKeyStorage) -> T) async -> T {
        await withCheckedContinuation { continuation in
            Self.queues[provider]!.async {
                continuation.resume(returning: action(storage))
            }
        }
    }

    package func has(_ provider: Publisher) async -> Bool {
        await perform(provider) { $0.has(provider) }
    }

    package func load(_ provider: Publisher, interactive: Bool = true) async throws -> PublishingAccount {
        try Task.checkCancellation()
        let result = await perform(provider) { store in
            Result { try store.load(provider, interactive: interactive) }
        }
        try Task.checkCancellation()
        return try result.get()
    }

    package func save(_ provider: Publisher, _ entry: PublishingAccount, replace: Bool = true) async throws {
        try Task.checkCancellation()
        try await perform(provider) { store in
            Result { try store.save(provider, entry, replace: replace) }
        }.get()
    }

    package func remove(_ provider: Publisher) async throws {
        try Task.checkCancellation()
        try await perform(provider) { store in Result { try store.remove(provider) } }.get()
    }
}
