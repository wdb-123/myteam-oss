import Foundation
import MyteamCore

/// Self-owned public accounts. No third-party OAuth grant or website cookie.
package struct WeChatOfficial: Sendable {
    private struct Keys: Codable {
        let appID: String
        let secret: String
    }
    private static let service = "wechat-api"
    package static var aliases: [String] { ChannelVault.accounts(service) }
    package static func forget(_ alias: String) throws { try ChannelVault.remove(service,alias) }

    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
    package typealias Transport = @Sendable (URLRequest) async throws -> Data
    private let transport: Transport
    package init() {
        transport = { request in
            let config = URLSessionConfiguration.ephemeral
            config.httpCookieStorage = nil
            config.urlCredentialStorage = nil
            config.urlCache = nil
            config.timeoutIntervalForResource = 25
            let session = URLSession(configuration:config,delegate:NoRedirect(),delegateQueue:nil)
            defer { session.invalidateAndCancel() }
            let (data,response) = try await session.data(for:request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw ClientError("微信接口未返回成功响应，已停止请求。")
            }
            return data
        }
    }
    // Test transports operate exclusively on synthetic input.
    private init(mock: @escaping Transport) { transport = mock }

    package struct Cover: Decodable, Identifiable, Sendable {
        package let media_id: String
        package let name: String
        package var id: String { media_id }
    }
    private struct Article: Decodable {
        let title: String
        let thumb_media_id: String
        let content: String
    }
    private struct Reply: Decodable {
        let news_item: [Article]?
        let item: [Cover]?
        let errcode: Int?
        let access_token: String?
        let expires_in: Int?
        let media_id: String?
    }
    package static func message(_ code: Int) -> String {
        let reason = switch code {
        case 40013: "请核对公众号 AppID"
        case 40001, 40125: "请核对 AppSecret 与 AppID 是否匹配"
        case 40164: "当前出口 IP 不在公众号接口白名单中，请在微信开发设置核对"
        case 89501,89503: "请管理员在微信中核对接口调用 IP 的授权请求"
        case 48001,48004: "该公众号没有对应接口权限，请核对微信接口权限"
        case 40007,41005: "请核对封面是否为本公众号的永久图片素材 ID"
        case 40014,42001: "访问令牌无效或已过期，请先重新校验"
        case 45009,45011: "接口调用达到限制，请稍后再试"
        default: "微信接口未通过，请核对账号配置与接口权限"
        }
        return "\(reason)（微信 \(code)）。"
    }

    private func post(_ path: String, body: [String:Any], token: String? = nil) async throws -> Reply {
        var parts = URLComponents()
        parts.scheme = "https"
        parts.host = "api.weixin.qq.com"
        parts.path = "/cgi-bin/" + path
        if let token { parts.queryItems = [URLQueryItem(name:"access_token",value:token)] }
        guard let url = parts.url else { throw ClientError("微信接口地址错误。") }
        var request = URLRequest(url:url,cachePolicy:.reloadIgnoringLocalCacheData,timeoutInterval:20)
        request.httpMethod = "POST"
        request.setValue("application/json; charset=utf-8",forHTTPHeaderField:"Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject:body)
        let data: Data
        do { data = try await transport(request) }
        catch is CancellationError { throw CancellationError() }
        catch { throw ClientError("微信接口请求未完成，请检查网络。") }
        try Task.checkCancellation()
        guard let reply = try? JSONDecoder().decode(Reply.self,from:data) else { throw ClientError("微信返回格式异常。") }
        if let code = reply.errcode, code != 0 { throw ClientError(Self.message(code)) }
        return reply
    }

    private func access(_ keys: Keys) async throws -> String {
        guard keys.appID.hasPrefix("wx"), keys.appID.count == 18,
              keys.appID.dropFirst(2).allSatisfy(\.isHexDigit),
              (16...128).contains(keys.secret.utf8.count), keys.secret.allSatisfy({ $0.isASCII && !$0.isWhitespace }) else {
            throw ClientError("请填写公众号 AppID（wx 开头的 18 位）和 AppSecret。")
        }
        let reply = try await post("stable_token",body:["grant_type":"client_credential",
            "appid":keys.appID,"secret":keys.secret,"force_refresh":false])
        guard let token = reply.access_token, !token.isEmpty, (reply.expires_in ?? 0) > 0
        else { throw ClientError("微信没有返回有效的访问令牌。") }
        return token
    }

    package func connect(alias: String, appID: String, secret: String) async throws {
        guard ChannelPlan.validAlias(alias) else { throw ClientError("代号使用 1–32 位英文、数字、短横线或下划线，不能以短横线开头。") }
        let keys = Keys(appID:appID.trimmingCharacters(in:.whitespacesAndNewlines),secret:secret.trimmingCharacters(in:.whitespacesAndNewlines))
        let update = Self.aliases.contains(alias)
        if update, try stored(alias).appID != keys.appID {
            throw ClientError("该代号已绑定另一个公众号，请换用新代号。")
        }
        _ = try await access(keys)
        try Task.checkCancellation()
        try ChannelVault.save(JSONEncoder().encode(keys),Self.service,alias,replace:update)
    }

    private func stored(_ alias: String) throws -> Keys {
        try JSONDecoder().decode(Keys.self,from:ChannelVault.read(Self.service,alias))
    }
    package func check(_ alias: String) async throws { _ = try await access(stored(alias)) }

    package func covers(_ alias: String) async throws -> [Cover] {
        try await images(token:access(stored(alias)))
    }
    private func images(token: String) async throws -> [Cover] {
        let result = try await post("material/batchget_material",body:["type":"image","offset":0,"count":20],token:token)
        guard let items = result.item else { throw ClientError("未能读取公众号永久图片素材。") }
        return items
    }
    package func draft(_ plan: ChannelPlan) async throws -> String {
        try plan.validate()
        guard plan.outlet == .officialAccount, plan.route == .official else { throw ClientError("请先选择公众号官方接口。") }
        return try await sendDraft(plan,token:access(stored(plan.account)))
    }

    private func content(_ plan: ChannelPlan) -> String {
        let text = plan.body.replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;")
            .replacingOccurrences(of:">",with:"&gt;").replacingOccurrences(of:"\n",with:"<br/>")
        return "<p>\(text)</p>"
    }

    private func sendDraft(_ plan: ChannelPlan, token: String) async throws -> String {
        let article = ["title":plan.title, "content":content(plan), "thumb_media_id":plan.coverID ?? ""]
        let reply = try await post("draft/add",body:["articles":[article]],token:token)
        guard let media = reply.media_id, !media.isEmpty else { throw ClientError("未收到草稿编号，请先在公众号后台核对。") }
        return media
    }

    package func verifyDraft(_ plan: ChannelPlan, id: String) async throws {
        try plan.validate()
        guard plan.route == .official, !id.isEmpty else { throw ClientError("没有可回读的微信草稿。") }
        try await compare(plan,id:id,token:access(stored(plan.account)))
    }

    private func compare(_ plan: ChannelPlan, id: String, token: String) async throws {
        let reply = try await post("draft/get",body:["media_id":id],token:token)
        guard let articles = reply.news_item, articles.count == 1, let article = articles.first else {
            throw ClientError("微信没有返回预期的单篇草稿。")
        }
        // Be conservative when the platform rewrites markup. Never render remote HTML.
        func canonical(_ value: String) -> String {
            value.trimmingCharacters(in:.whitespacesAndNewlines)
                .replacingOccurrences(of:"<br />",with:"<br/>")
                .replacingOccurrences(of:"<br>",with:"<br/>")
        }
        guard article.title == plan.title, article.thumb_media_id == plan.coverID,
              canonical(article.content) == canonical(content(plan)) else {
            throw ClientError("微信草稿与本机稿件或排版有差异，请在后台人工核对。")
        }
    }

    package static func verifyProtocol() async throws {
        let sample = Keys(appID:"wx0123456789abcdef",secret:String(repeating:"s",count:32))
        let api = Self(mock:{ req in
            precondition(req.url?.host == "api.weixin.qq.com" && req.url?.scheme == "https" && req.httpMethod == "POST")
            let body = try JSONSerialization.jsonObject(with:req.httpBody!) as! [String:Any]
            if req.url?.path == "/cgi-bin/stable_token" {
                precondition(req.url?.query == nil && body["force_refresh"] as? Bool == false && body["secret"] as? String == sample.secret)
                return Data(#"{"access_token":"test-token","expires_in":7200}"#.utf8)
            }
            if req.url?.path == "/cgi-bin/material/batchget_material" {
                precondition(body["type"] as? String == "image")
                return Data(#"{"item":[{"name":"demo","media_id":"cover"}]}"#.utf8)
            }
            if req.url?.path == "/cgi-bin/draft/get" {
                precondition(body["media_id"] as? String == "mock-draft")
                return Data(#"{"news_item":[{"title":"测试","thumb_media_id":"cover","content":"<p>&lt;x&gt;&amp;<br>正文</p>"}]}"#.utf8)
            }
            precondition(req.url?.path == "/cgi-bin/draft/add" && req.url?.query == "access_token=test-token")
            let article = (body["articles"] as! [[String:String]])[0]
            precondition(article["content"] == "<p>&lt;x&gt;&amp;<br/>正文</p>" && article["thumb_media_id"] == "cover")
            return Data(#"{"media_id":"mock-draft"}"#.utf8)
        })
        var plan = ChannelPlan(.officialAccount,campaign:Campaign())
        plan.body = "<x>&\n正文"; plan.coverID = "cover"
        plan.title = "测试"
        let token = try await api.access(sample)
        let materials = try await api.images(token:token)
        precondition(materials.first?.id == plan.coverID)
        let media = try await api.sendDraft(plan,token:token)
        try await api.compare(plan,id:media,token:token)
        for field in 0..<3 {
            var different = plan
            if field == 0 { different.title += "!" }
            if field == 1 { different.body += "!" }
            if field == 2 { different.coverID = "other" }
            do { try await api.compare(different,id:media,token:token); preconditionFailure() }
            catch { precondition(error.localizedDescription.contains("差异")) }
        }
        for response in [#"{"errcode":40164,"errmsg":"sensitive"}"#, "{}", #"{"access_token":"abc","expires_in":0}"#] {
            do { _ = try await Self(mock:{ _ in Data(response.utf8) }).access(sample); preconditionFailure() }
            catch { precondition(!error.localizedDescription.contains("sensitive")) }
        }
    }
}
