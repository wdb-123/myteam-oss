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
    /// When the stored item last changed. Reading it never asks for the keychain password.
    func stamp(_ provider: Publisher) -> Date?
}

package extension StudioKeyStorage {
    /// Storage without a change date is read every time.
    func stamp(_ provider: Publisher) -> Date? { nil }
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
    func stamp(_ p: Publisher) -> Date? {
        var request = item(p), result: CFTypeRef?
        request[kSecReturnAttributes] = true
        request[kSecMatchLimit] = kSecMatchLimitOne
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let attributes = result as? [CFString: Any] else { return nil }
        return attributes[kSecAttrModificationDate] as? Date
    }
    func load(_ p: Publisher, interactive: Bool) throws -> PublishingAccount {
        var request = item(p), result: CFTypeRef?
        request[kSecReturnData] = true
        if !interactive {
            let context = LAContext()
            context.interactionNotAllowed = true
            request[kSecUseAuthenticationContext] = context
            // The context covers Touch ID. The login keychain's "allow this app" dialog needs this flag.
            request[kSecUseAuthenticationUI] = kSecUseAuthenticationUIFail
        }
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            if !interactive {
                throw ClientError("无法自动读取钥匙串，请在宣发中心「账号」页点「刷新」并允许访问。")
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
    private let cache = StudioKeyCache()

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
        let cache = self.cache
        let result = await perform(provider) { store in
            Result {
                // A repeated read of an unchanged item uses the copy already read, so one refresh asks at most once.
                let before = store.stamp(provider)
                if let before, let kept = cache.entry(provider, stamp: before) { return kept }
                let entry = try store.load(provider, interactive: interactive)
                cache.keep(provider, entry, stamp: before.flatMap { _ in store.stamp(provider) })
                return entry
            }
        }
        try Task.checkCancellation()
        return try result.get()
    }

    package func save(_ provider: Publisher, _ entry: PublishingAccount, replace: Bool = true) async throws {
        try Task.checkCancellation()
        let cache = self.cache
        try await perform(provider) { store in
            Result {
                cache.keep(provider, nil, stamp: nil)
                try store.save(provider, entry, replace: replace)
                cache.keep(provider, entry, stamp: store.stamp(provider))
            }
        }.get()
    }

    package func remove(_ provider: Publisher) async throws {
        try Task.checkCancellation()
        let cache = self.cache
        try await perform(provider) { store in
            Result {
                cache.keep(provider, nil, stamp: nil)
                try store.remove(provider)
            }
        }.get()
    }
}

/// The last credential read for each provider, with the item's change date at that time.
/// Another window or process that replaces the item changes the date, so the next read goes to the keychain.
private final class StudioKeyCache: @unchecked Sendable {
    private let lock = NSLock()
    private var entries: [Publisher: (entry: PublishingAccount, stamp: Date)] = [:]

    func entry(_ provider: Publisher, stamp: Date) -> PublishingAccount? {
        lock.withLock { entries[provider].flatMap { $0.stamp == stamp ? $0.entry : nil } }
    }

    func keep(_ provider: Publisher, _ entry: PublishingAccount?, stamp: Date?) {
        lock.withLock {
            if let entry, let stamp { entries[provider] = (entry, stamp) } else { entries[provider] = nil }
        }
    }
}
