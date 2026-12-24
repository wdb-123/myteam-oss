import Foundation
import Security

/// Myteam 账号：与官网共用的邮箱验证码登录，以及登录后的启动统计。
/// 服务端见 website/server。只发送账号和使用统计，从不发送聊天、任务或项目内容。
public struct AccountUser: Sendable, Codable, Equatable {
    public let id: Int
    public let email: String
    public let name: String
    public init(id: Int, email: String, name: String) {
        self.id = id
        self.email = email
        self.name = name
    }
}

public struct AccountLogin: Sendable, Equatable {
    public let token: String
    public let user: AccountUser
    public let isNew: Bool
}

private final class AccountNoForward: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

public struct AccountAPI: Sendable {
    public typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)

    /// 官网账号服务。本地开发可用
    /// `defaults write local.myteam.staff myteam.account.server http://127.0.0.1:8765` 覆盖，
    /// 删除该设置即恢复官网：`defaults delete local.myteam.staff myteam.account.server`。
    public static let defaultServer = URL(string: "https://myteam.sale")!
    public static let serverKey = "myteam.account.server"

    public static var configuredServer: URL {
        if let text = UserDefaults.standard.string(forKey: serverKey), let url = override(text) { return url }
        return defaultServer
    }

    /// 只接受 https，或本机开发用的 http，免得登录凭证以明文发到别的机器。
    public static func override(_ text: String) -> URL? {
        guard let url = URL(string: text.trimmingCharacters(in: .whitespaces)), let scheme = url.scheme?.lowercased(),
              let host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if scheme == "https" { return url }
        if scheme == "http", ["127.0.0.1", "localhost", "::1"].contains(host) { return url }
        return nil
    }

    public let server: URL
    private let transport: Transport

    public init(server: URL = AccountAPI.configuredServer, transport: Transport? = nil) {
        self.server = server
        self.transport = transport ?? { request in
            let session = URLSession(configuration: .ephemeral, delegate: AccountNoForward(), delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }

    private func call(_ method: String, _ path: String, body: [String: Any]? = nil, token: String? = nil) async throws -> (Int, [String: Any]) {
        var request = URLRequest(url: server.appending(path: path), timeoutInterval: 15)
        request.httpMethod = method
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        if let token { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        let (data, status): (Data, Int)
        do { (data, status) = try await transport(request) }
        catch { throw ClientError("连不上 Myteam 账号服务，请检查网络后重试。") }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return (status, object)
    }

    private static func failure(_ status: Int, _ object: [String: Any]) -> ClientError {
        if let message = object["message"] as? String, !message.isEmpty { return ClientError(message) }
        switch status {
        case 429: return ClientError("请求太频繁，请稍后再试。")
        case 401: return ClientError("登录已失效，请重新登录。")
        default: return ClientError("账号服务暂时不可用（\(status)）。")
        }
    }

    public static func validEmail(_ text: String) -> String? {
        let email = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parts = email.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, parts[1].contains("."), !parts[1].hasPrefix("."), !parts[1].hasSuffix("."),
              email.count <= 254, !email.contains(where: \.isWhitespace) else { return nil }
        return email
    }

    /// 发送验证码，返回多少秒后可以重发。
    public func requestCode(email: String) async throws -> Int {
        guard let email = Self.validEmail(email) else { throw ClientError("邮箱格式不对。") }
        let (status, object) = try await call("POST", "api/auth/code", body: ["email": email])
        guard status == 200 else { throw Self.failure(status, object) }
        return object["resendAfter"] as? Int ?? 60
    }

    public func verify(email: String, code: String, name: String = "", device: String = "", appVersion: String = "", installID: String = "") async throws -> AccountLogin {
        guard let email = Self.validEmail(email) else { throw ClientError("邮箱格式不对。") }
        let digits = code.filter { $0.isASCII && $0.isNumber }
        guard digits.count == 6 else { throw ClientError("请输入 6 位验证码。") }
        let body: [String: Any] = [
            "email": email, "code": digits, "name": name.trimmingCharacters(in: .whitespacesAndNewlines),
            "client": "app", "device": device, "appVersion": appVersion, "anonId": installID,
        ]
        let (status, object) = try await call("POST", "api/auth/verify", body: body)
        guard status == 200, let token = object["token"] as? String, !token.isEmpty,
              let user = Self.user(object["user"]) else { throw Self.failure(status, object) }
        return AccountLogin(token: token, user: user, isNew: object["isNew"] as? Bool ?? false)
    }

    /// 当前登录的用户；令牌失效时返回 nil。
    public func currentUser(token: String) async throws -> AccountUser? {
        let (status, object) = try await call("GET", "api/me", token: token)
        if status == 401 { return nil }
        guard status == 200 else { throw Self.failure(status, object) }
        return Self.user(object["user"])
    }

    /// 注销账号。confirm 必须是当前账号的邮箱。
    public func deleteAccount(token: String, confirm: String) async throws {
        let body: [String: Any] = ["confirm": confirm.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()]
        let (status, object) = try await call("DELETE", "api/me", body: body, token: token)
        guard status == 200 else { throw Self.failure(status, object) }
    }

    public func logout(token: String) async {
        _ = try? await call("POST", "api/auth/logout", body: [:], token: token)
    }

    public func send(event name: String, props: [String: String], token: String?, installID: String, appVersion: String) async throws {
        let event: [String: Any] = ["name": name, "props": props]
        let body: [String: Any] = ["client": "app", "anonId": installID, "appVersion": appVersion, "events": [event]]
        let (status, object) = try await call("POST", "api/events", body: body, token: token)
        guard status == 200 else { throw Self.failure(status, object) }
    }

    private static func user(_ value: Any?) -> AccountUser? {
        guard let dict = value as? [String: Any], let id = dict["id"] as? Int, let email = dict["email"] as? String else { return nil }
        return AccountUser(id: id, email: email, name: dict["name"] as? String ?? "")
    }
}

/// 登录令牌存在钥匙串，仅本机、解锁后可读，不随 iCloud 同步。
public enum AccountKeychain {
    static let service = "local.myteam.staff.account.v1"
    static let account = "session"

    private static func query() -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    public static func token() -> String? {
        var q = query()
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    public static func save(_ token: String) throws {
        let data = Data(token.utf8)
        var add = query()
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        add[kSecAttrSynchronizable as String] = false
        var status = SecItemAdd(add as CFDictionary, nil)
        if status == errSecDuplicateItem {
            status = SecItemUpdate(query() as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        }
        guard status == errSecSuccess else { throw ClientError("无法把登录状态保存到钥匙串（\(status)）。") }
    }

    public static func remove() {
        _ = SecItemDelete(query() as CFDictionary)
    }
}

/// 启动统计：仅在已登录且用户没关闭「发送使用统计」时发送一条 app_launch。
public enum UsageReporter {
    public static let enabledKey = "myteam.account.usageStats"
    static let installKey = "myteam.account.installID"

    public static var enabled: Bool {
        UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true
    }

    public static var installID: String {
        if let id = UserDefaults.standard.string(forKey: installKey), !id.isEmpty { return id }
        let id = UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: installKey)
        return id
    }

    public static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }

    public static var deviceName: String {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        return "macOS \(v.majorVersion).\(v.minorVersion).\(v.patchVersion)"
    }

    static var chip: String {
        #if arch(arm64)
        return "arm64"
        #else
        return "x86_64"
        #endif
    }

    /// 启动统计的全部字段。隐私说明里列的就是这些，改动时同步更新 website/privacy.html。
    public static func launchProps() -> [String: String] {
        ["build": build, "os": deviceName, "arch": chip]
    }

    public static func reportLaunch(api: AccountAPI = AccountAPI(), token: String? = AccountKeychain.token()) async {
        guard enabled, let token, !appVersion.isEmpty else { return }
        try? await api.send(event: "app_launch", props: launchProps(), token: token, installID: installID, appVersion: appVersion)
    }
}
