import CryptoKit
import Foundation
import Security

/// The production relay reserves app sessions for Macs. Use the same phone session
/// as /remote, without sharing cookies with Safari or writing them to a cookie jar.
struct PhoneSession: Codable {
    let token: String
    let key: Data
    var pin: Pin?
    struct Pin: Codable {
        let id: String
        let publicKey: String
    }

    static func login(email: String, code: String, server: URL = AccountAPI.defaultServer) async throws -> Self {
        guard let email = AccountAPI.validEmail(email), code.count == 6,
              code.allSatisfy({ $0.isASCII && $0.isNumber }) else { throw ClientError("请填写邮箱和 6 位验证码。") }
        let url = server.appending(path: "api/auth/verify")
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(["email":email, "code":code, "client":"web", "device":"Myteam iPhone"])
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config, delegate: AccountNoForward(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              let value = http.value(forHTTPHeaderField: "Set-Cookie"),
              let cookie = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": value], for: url)
                .first(where: { $0.name == "mt_session" && !$0.value.isEmpty }) else {
            let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            throw ClientError(body?["message"] as? String ?? "登录失败，请检查验证码。")
        }
        return Self(token: cookie.value, key: P256.KeyAgreement.PrivateKey().rawRepresentation)
    }

    var privateKey: P256.KeyAgreement.PrivateKey {
        get throws { try P256.KeyAgreement.PrivateKey(rawRepresentation: key) }
    }

    func channel(mac: RemoteDevice, phone: String) throws -> PhoneChannel {
        guard mac.isMac, mac.link == .approved, pin?.id == mac.id, pin?.publicKey == mac.publicKey else {
            throw ClientError("这台 Mac 尚未配对或密钥已变化。")
        }
        let shared = try RemoteCrypto.sharedKey(privateKey, peer: mac.publicKey, macID: mac.id, phoneID: phone)
        return PhoneChannel(mac: mac.id, phone: phone, key: shared)
    }

    private static var query: [String:Any] {
        [kSecClass as String:kSecClassGenericPassword, kSecAttrService as String:"sale.myteam.phone",
         kSecAttrAccount as String:"relay"]
    }

    static func load() throws -> Self? {
        var q = query
        q[kSecReturnData as String] = true
        var item: CFTypeRef?
        let result = SecItemCopyMatching(q as CFDictionary, &item)
        if result == errSecItemNotFound { return nil }
        guard result == errSecSuccess, let data = item as? Data else { throw ClientError("请解锁 iPhone 再试。") }
        return try JSONDecoder().decode(Self.self, from: data)
    }

    static func save(_ value: Self?) throws {
        let q = query as CFDictionary
        if let value {
            let attrs = [kSecValueData as String: try JSONEncoder().encode(value) as Any,
                         kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]
            let status = SecItemUpdate(q, attrs as CFDictionary)
            if status == errSecSuccess { return }
            if status == errSecItemNotFound,
               SecItemAdd(query.merging(attrs) { _, new in new } as CFDictionary, nil) == errSecSuccess { return }
        } else if [errSecSuccess, errSecItemNotFound].contains(SecItemDelete(q)) { return }
        throw ClientError("无法更新 iPhone 钥匙串，请解锁后重试。")
    }
}

struct PhoneChannel {
    let mac: String
    let phone: String
    let key: SymmetricKey

    func send(_ packet: RemotePacket, via api: RemoteAPI) async throws {
        let body = try RemoteCrypto.seal(packet, key: key, from: phone, to: mac)
        try await api.send(body, to: mac)
    }

    func receive(_ item: RemoteInbound) throws -> RemotePacket {
        guard item.from == mac else { throw ClientError("消息来源不匹配。") }
        let packet = try RemoteCrypto.open(item.body, key: key, from: mac, to: phone)
        guard packet.v == 1 else { throw ClientError("请更新 Myteam。") }
        return packet
    }

    /// One 48 KB piece of a paper (`paper-v2`): 1, the transfer id, a big-endian offset, then the bytes.
    /// Sealed with the same key and direction as packets, so only the paired Mac can produce it.
    func frame(_ item: RemoteInbound) -> RemotePacket? {
        guard item.from == mac, let data = Data(base64Encoded: item.body),
              let box = try? AES.GCM.SealedBox(combined: data),
              let plain = try? AES.GCM.open(box, using: key, authenticating: Data("\(mac)>\(phone)".utf8)),
              plain.count > 41, plain.first == 1 else { return nil }
        let bytes = [UInt8](plain)
        guard let id = String(bytes: bytes[1..<37], encoding: .utf8), UUID(uuidString: id) != nil else { return nil }
        let offset = bytes[37..<41].reduce(0) { $0 << 8 | Int($1) }
        var packet = RemotePacket("paperBlock", id: id, n: offset)
        packet.bytes = Data(bytes[41...])
        return packet
    }
}
