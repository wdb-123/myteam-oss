import CryptoKit
import Foundation
import LocalAuthentication
import Security

/// Account login and this Mac's phone pairing share one ACL. No other secrets belong here.
package enum SessionItem: String, Sendable {
    case session = "local.myteam.staff.session.v2"
    case login = "local.myteam.staff.account.v1"
    case pairing = "local.myteam.staff.remote.v1"
}

package enum SessionAccessError: LocalizedError {
    case locked, invalid
    package var errorDescription: String? {
        switch self {
        case .locked: "钥匙串尚未授权。请在「设置 → 账号」中恢复访问。"
        case .invalid: "无法验证已有登录或配对信息，已保留原记录。"
        }
    }
}

package protocol SessionStorage: Sendable {
    func read(_ item: SessionItem, interactive: Bool) throws -> Data?
    func write(_ data: Data, creating: Bool) throws
    func retire(_ item: SessionItem)
}

private struct LoginKeychain: SessionStorage {
    private func query(_ item: SessionItem, interactive: Bool = false) -> [CFString: Any] {
        var q: [CFString: Any] = [kSecClass:kSecClassGenericPassword, kSecAttrService:item.rawValue,
                                  kSecAttrAccount:item == .pairing ? "p256" : "session"]
        if !interactive {
            let context = LAContext()
            context.interactionNotAllowed = true
            q[kSecUseAuthenticationContext] = context
            // The legacy login keychain also needs the explicit no-UI policy.
            q[kSecUseAuthenticationUI] = kSecUseAuthenticationUIFail
        }
        return q
    }

    // The file-based login keychain can ignore LAContext and the SecItem flag
    // for ACL changes after a rebuild. Restore the original state immediately.
    // No suspension or network calls while interaction is disabled.
    private func silent<T>(_ work: () throws -> T) throws -> T {
        var previous = DarwinBoolean(false)
        try check(SecKeychainGetUserInteractionAllowed(&previous))
        try check(SecKeychainSetUserInteractionAllowed(false))
        defer { _ = SecKeychainSetUserInteractionAllowed(previous.boolValue) }
        return try work()
    }

    private func check(_ status: OSStatus) throws {
        switch status {
        case errSecSuccess: return
        case errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled: throw SessionAccessError.locked
        default: throw ClientError("钥匙串暂时不可用（\(status)）。")
        }
    }

    func read(_ item: SessionItem, interactive: Bool) throws -> Data? {
        var q = query(item, interactive: interactive)
        q[kSecReturnData] = true
        q[kSecMatchLimit] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = interactive ? SecItemCopyMatching(q as CFDictionary, &result)
            : try silent { SecItemCopyMatching(q as CFDictionary, &result) }
        if status == errSecItemNotFound { return nil }
        try check(status)
        guard let data = result as? Data else { throw SessionAccessError.invalid }
        return data
    }

    func write(_ data: Data, creating: Bool) throws {
        var q = query(.session)
        if creating {
            q[kSecAttrLabel] = "Myteam 登录和手机遥控"
            q[kSecAttrAccessible] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            q[kSecAttrSynchronizable] = false
            q[kSecValueData] = data
            try check(silent { SecItemAdd(q as CFDictionary, nil) })
        } else {
            try check(silent { SecItemUpdate(q as CFDictionary, [kSecValueData:data] as CFDictionary) })
        }
    }

    func retire(_ item: SessionItem) {
        guard item != .session else { return }
        // Only after successful read-back. An inaccessible old item must never prompt.
        _ = try? silent { SecItemDelete(query(item) as CFDictionary) }
    }
}

/// Serializes launch, telemetry, settings and reconnects. Only the explicit restore
/// action in Settings can request user interaction, at most once per click.
public actor AccountSession {
    public static let shared = AccountSession(storage: LoginKeychain())
    private struct Record: Codable, Equatable {
        var token: String?
        var pairing: Data?
    }
    private let storage: any SessionStorage
    private var cached: Record?
    private var exists = false
    package init(storage: any SessionStorage) { self.storage = storage }

    private func load(authorize: Bool = false) throws -> Record {
        if let cached { return cached }
        var canPrompt = authorize
        func read(_ item: SessionItem) throws -> Data? {
            do { return try storage.read(item, interactive: false) }
            catch SessionAccessError.locked where canPrompt {
                canPrompt = false
                return try storage.read(item, interactive: true)
            }
        }
        if let data = try read(.session) {
            guard let record = try? JSONDecoder().decode(Record.self, from: data) else { throw SessionAccessError.invalid }
            exists = true
            cached = record
            return record
        }
        let login = try read(.login)
        let pairing = try read(.pairing)
        let record = Record(token: login.flatMap { String(data: $0, encoding: .utf8) }, pairing: pairing)
        guard login == nil || record.token?.isEmpty == false,
              pairing.map({ (try? P256.KeyAgreement.PrivateKey(rawRepresentation: $0)) != nil }) ?? true else {
            throw SessionAccessError.invalid
        }
        if login != nil || pairing != nil {
            try persist(record)
            if login != nil { storage.retire(.login) }
            if pairing != nil { storage.retire(.pairing) }
        } else {
            cached = record
        }
        return record
    }

    private func persist(_ record: Record) throws {
        let data = try JSONEncoder().encode(record)
        try storage.write(data, creating: !exists)
        cached = nil
        guard try storage.read(.session, interactive: false) == data else { throw SessionAccessError.invalid }
        exists = true
        cached = record
    }

    public func token(authorize: Bool = false) throws -> String? { try load(authorize: authorize).token }

    public func setToken(_ token: String?) throws {
        var record = try load()
        record.token = token
        try persist(record)
    }

    public func remoteLogin() throws -> (String, P256.KeyAgreement.PrivateKey)? {
        var record = try load()
        guard let token = record.token else { return nil }
        if let data = record.pairing {
            guard let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: data) else { throw SessionAccessError.invalid }
            return (token, key)
        }
        let key = P256.KeyAgreement.PrivateKey()
        record.pairing = key.rawRepresentation
        try persist(record)
        return (token, key)
    }

    public func forgetPairing() throws {
        var record = try load()
        guard record.pairing != nil else { return }
        record.pairing = nil
        try persist(record)
    }
}
