import Foundation
import MyteamCore

/// AccountAPI 的请求格式和应答解析，用假的传输层，不连网络、不碰钥匙串。
@MainActor func checkAccountClient() async throws {
    final class Seen: @unchecked Sendable {
        var requests: [URLRequest] = []
        let lock = NSLock()
        func add(_ r: URLRequest) { lock.lock(); requests.append(r); lock.unlock() }
    }
    let seen = Seen()
    let server = URL(string: "https://myteam.test")!
    let api = AccountAPI(server: server) { request in
        seen.add(request)
        let body = request.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        switch request.url!.path {
        case "/api/auth/code":
            precondition(body["email"] as? String == "don@example.com")
            return (Data(#"{"ok":true,"resendAfter":45}"#.utf8), 200)
        case "/api/auth/verify":
            precondition(body["client"] as? String == "app" && body["code"] as? String == "123456")
            if body["email"] as? String == "wrong@example.com" {
                return (Data(#"{"error":"invalid_code","message":"验证码不正确"}"#.utf8), 400)
            }
            return (Data(#"{"ok":true,"isNew":true,"token":"tok-1","user":{"id":7,"email":"don@example.com","name":"Don"}}"#.utf8), 200)
        case "/api/me" where request.httpMethod == "DELETE":
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok-1")
            if body["confirm"] as? String == "don@example.com" { return (Data(#"{"ok":true}"#.utf8), 200) }
            return (Data(#"{"error":"confirm_mismatch","message":"请输入当前账号的邮箱确认注销"}"#.utf8), 400)
        case "/api/me":
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer tok-1" {
                return (Data(#"{"user":{"id":7,"email":"don@example.com","name":"Don"}}"#.utf8), 200)
            }
            return (Data(#"{"user":null}"#.utf8), 200)
        case "/api/events":
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer tok-1")
            let events = body["events"] as? [[String: Any]] ?? []
            precondition(body["client"] as? String == "app" && events.first?["name"] as? String == "app_launch")
            let props = events.first?["props"] as? [String: String] ?? [:]
            // 启动统计只允许这几个字段
            precondition(Set(props.keys).isSubset(of: ["build", "os", "arch"]))
            return (Data(#"{"ok":true,"accepted":1}"#.utf8), 200)
        default:
            return (Data(), 404)
        }
    }

    expect(AccountAPI.validEmail("  Don@Example.com ") == "don@example.com", "email is trimmed and lowercased")
    expect(AccountAPI.validEmail("no-at-sign") == nil && AccountAPI.validEmail("a@b") == nil && AccountAPI.validEmail("a b@c.com") == nil,
           "bad emails are rejected locally")

    let resend = try await api.requestCode(email: "Don@example.com")
    expect(resend == 45, "resend delay is read from the server")

    let login = try await api.verify(email: "don@example.com", code: "123 456", name: "Don", installID: "install-1")
    expect(login.token == "tok-1" && login.isNew && login.user == AccountUser(id: 7, email: "don@example.com", name: "Don"),
           "verify returns token and user")

    do {
        _ = try await api.verify(email: "wrong@example.com", code: "123456")
        expect(false, "wrong code must throw")
    } catch {
        expect(error.localizedDescription == "验证码不正确", "server message is shown for a wrong code")
    }
    do {
        _ = try await api.verify(email: "don@example.com", code: "12")
        expect(false, "short code must throw before any request")
    } catch {}

    let current = try await api.currentUser(token: "tok-1")
    let expired = try await api.currentUser(token: "expired")
    expect(current?.id == 7, "current user with valid token")
    expect(expired == nil, "expired token means signed out")

    do {
        try await api.deleteAccount(token: "tok-1", confirm: "other@example.com")
        expect(false, "delete with wrong confirmation must throw")
    } catch {
        expect(error.localizedDescription == "请输入当前账号的邮箱确认注销", "delete needs the account email")
    }
    try await api.deleteAccount(token: "tok-1", confirm: " Don@Example.com ")

    try await api.send(event: "app_launch", props: UsageReporter.launchProps(), token: "tok-1", installID: "install-1", appVersion: "0.26.39")
    expect(seen.requests.allSatisfy { $0.url!.host() == "myteam.test" }, "all requests go to the configured server")

    expect(AccountAPI.defaultServer.absoluteString == "https://myteam.sale", "the app signs in on the public website by default")
    expect(AccountAPI.override("https://staging.myteam.sale")?.host() == "staging.myteam.sale", "https override is accepted")
    expect(AccountAPI.override(" http://127.0.0.1:8765 ")?.port == 8765, "local development server is accepted")
    expect(AccountAPI.override("http://localhost:8765") != nil, "localhost is accepted")
    expect(AccountAPI.override("http://203.0.113.5") == nil, "plain http to another machine is refused")
    expect(AccountAPI.override("ftp://myteam.sale") == nil && AccountAPI.override("not a url") == nil, "other schemes are refused")
}
