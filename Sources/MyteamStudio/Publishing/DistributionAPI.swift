import Foundation
import MyteamCore
@preconcurrency import AVFoundation
import ImageIO

package struct PublishingAccount: Sendable, Codable, Equatable {
    package let profile: String
    let secret: String
    package func validated() throws -> Self { try Self(profile:profile,secret:secret) }
    package init(profile: String, secret: String) throws {
        let name = profile.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...150).contains(name.count), name.allSatisfy({ $0.isLetter || $0.isNumber || "_@.-".contains($0) }),
              (8...4096).contains(key.count), key.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw ClientError("请填写有效的账号标识和接口令牌，不要填密码。")
        }
        self.profile = name
        self.secret = key
    }
}

package struct OverseasProfile: Sendable, Equatable {
    package static let outlets = Outlet.allCases.filter { $0.provider == .overseas }
    package let name: String
    package fileprivate(set) var channels: [Outlet:String] = [:]
    package fileprivate(set) var expired: Set<Outlet> = []
}

private final class NoForward: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

package struct DistributionAPI: Sendable {
    private typealias Object = [String:Any]
    package typealias Transport = @Sendable (URLRequest, URL?) async throws -> (Data, Int)
    private let transport: Transport
    package init(transport: Transport? = nil) {
        self.transport = transport ?? { request, file in
            let session = URLSession(configuration: .ephemeral, delegate: NoForward(), delegateQueue: nil)
            defer { session.finishTasksAndInvalidate() }
            let result: (Data, URLResponse)
            if let file { result = try await session.upload(for: request, fromFile: file) }
            else { result = try await session.data(for: request) }
            return (result.0, (result.1 as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }
    private struct Refused: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }
    private func call(_ provider: Publisher, _ account: PublishingAccount, _ path: String,
                      json: Data? = nil, video: URL? = nil, fields: [(String,String)] = []) async throws -> Object {
        let domestic = provider == .douyin
        let url = domestic ? URL(string: "https://open.douyin.com/api/douyin/v1/video/\(path)/")!
            .appending(queryItems: [.init(name: "open_id", value: account.profile)])
            : URL(string: "https://api.upload-post.com/api/" + path)!
        var request = URLRequest(url: url, timeoutInterval: video == nil ? 30 : 300)
        request.setValue(domestic ? account.secret : "Apikey " + account.secret, forHTTPHeaderField: domestic ? "access-token" : "Authorization")
        var file: URL?
        defer { if let file { try? FileManager.default.removeItem(at: file) } }
        if let video {
            let boundary = UUID().uuidString
            request.httpMethod = "POST"
            request.setValue("multipart/form-data; boundary=" + boundary, forHTTPHeaderField: "Content-Type")
            file = try Self.form(video, fields, boundary)
        } else if let json {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = json
        }
        let (raw, status) = try await transport(request, file)
        if path.hasPrefix("uploadposts/users") {
            switch status {
            case 401: throw ClientError("Upload-Post 密钥无效或已失效，请更新本机授权。")
            case 403: throw ClientError("Upload-Post 拒绝访问，请检查密钥权限、IP 限制和套餐。")
            case 429: throw ClientError("查询过于频繁，请稍后刷新。")
            default: break
            }
        }
        if [400,401,403,413,422,429].contains(status) { throw Refused(message: "接口拒绝（HTTP \(status)），请核实授权、额度和内容要求。") }
        guard (200..<300).contains(status), let root = try? JSONSerialization.jsonObject(with: raw) as? Object else {
            throw ClientError("未收到有效回执，请先在平台核实。")
        }
        guard domestic else { return root }
        guard let body = root["data"] as? Object, let code = body["error_code"] as? Int else { throw ClientError("抖音回执无法识别。") }
        guard code == 0 else { throw Refused(message: "抖音错误 \(code)，请检查发布权限和内容。") }
        return body
    }

    private static func form(_ source: URL, _ fields: [(String,String)], _ boundary: String) throws -> URL {
        let fm = FileManager.default
        let file = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        guard fm.createFile(atPath: file.path, contents: nil, attributes: [.posixPermissions: 0o600]) else { throw ClientError("无法创建临时文件。") }
        do {
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            let output = try FileHandle(forWritingTo: file)
            defer { try? output.close() }
            func line(_ s: String) throws { try output.write(contentsOf: Data((s + "\r\n").utf8)) }
            for (key, value) in fields {
                try line("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)")
            }
            try line("--\(boundary)\r\nContent-Disposition: form-data; name=\"video\"; filename=\"video.mp4\"\r\nContent-Type: video/mp4\r\n")
            while let data = try input.read(upToCount: 1_048_576), !data.isEmpty { try output.write(contentsOf: data) }
            try line("\r\n--\(boundary)--")
            return file
        } catch { try? fm.removeItem(at: file); throw error }
    }

    package func profileNames(secret: String) async throws -> [String] {
        // GET users takes the API key only. Never bind to a profile by array position.
        let credential = try PublishingAccount(profile:"lookup",secret:secret)
        let root = try await call(.overseas, credential, "uploadposts/users")
        guard root["success"] as? Bool != false, let profiles = root["profiles"] as? [Object] else {
            throw ClientError("无法识别 Upload-Post 账号列表，请重新检查授权。")
        }
        guard !profiles.isEmpty else { throw ClientError("请先在 Upload-Post 创建一个 Profile，再回来连接。") }
        var seen = Set<String>()
        return try profiles.map { item in
            guard let name = item["username"] as? String, seen.insert(name.lowercased()).inserted,
                  name != ".", name != "..", try PublishingAccount(profile:name,secret:secret).profile == name else {
                throw ClientError("Profile 数据缺失或重名，请在 Upload-Post 核对。")
            }
            return name
        }
    }

    // The list response may contain only a channel's handle. Use the selected
    // profile detail for its stable destination ID, including before publishing.
    package func overseasProfile(_ account: PublishingAccount) async throws -> OverseasProfile {
        let name = account.profile
        guard name != ".", name != "..", try account.validated() == account else {
            throw ClientError("无效的 Profile 名称。")
        }
        let root = try await call(.overseas, account, "uploadposts/users/" + name)
        guard root["success"] as? Bool != false, let profile = root["profile"] as? Object,
              profile["username"] as? String == name, let bindings = profile["social_accounts"] as? Object else {
            throw ClientError("无法核实原 Profile 的账号详情，请刷新或重新选择授权。")
        }
        var result = OverseasProfile(name:name)
        for outlet in OverseasProfile.outlets {
            guard let data = bindings[outlet.rawValue] as? Object else { continue }
            if let flag = data["reauth_required"], (flag as? Bool) != false {
                result.expired.insert(outlet)
                continue
            }
            guard let id = data["username"] as? String, !id.isEmpty, id.count <= 256,
                  id.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.union(.controlCharacters).contains($0) }) else { continue }
            let label = data["handle"] as? String ?? data["display_name"] as? String ?? ""
            let clean = label.components(separatedBy:.controlCharacters).joined().prefix(120)
            result.channels[outlet] = "\(name) · \(clean) [\(id)]"
        }
        return result
    }

    package func channels(_ account: PublishingAccount) async throws -> [Outlet:String] {
        try await overseasProfile(account).channels
    }

    /// Mint a link only on explicit request. Never save the URL or include it in an error.
    package func connectionURL(_ account: PublishingAccount, outlet: Outlet) async throws -> URL {
        guard outlet.provider == .overseas else { throw ClientError("此平台不使用海外授权。") }
        struct LinkRequest: Encodable {
            let username: String
            let platforms: [String]
            let preserve_settings = true
        }
        let body = try JSONEncoder().encode(LinkRequest(username:account.profile,platforms:[outlet.rawValue]))
        let reply = try await call(.overseas, account, "uploadposts/users/generate-jwt", json:body)
        guard reply["success"] as? Bool == true, reply["settings_preserved"] as? Bool == true,
              let raw = reply["access_url"] as? String,
              let parts = URLComponents(string:raw), parts.scheme == "https", parts.host == "app.upload-post.com",
              parts.port == nil, parts.user == nil, parts.password == nil, parts.fragment == nil,
              parts.percentEncodedPath == "/connect", let items = parts.queryItems, items.count == 1,
              items.first?.name == "token", let token = items.first?.value, !token.isEmpty,
              token.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || [45,46,95].contains($0) }),
              let url = parts.url else { throw ClientError("授权地址或设置保护未确认，请改用「管理绑定」。") }
        return url
    }

    /// Called once per confirmed destination. A lost response must never trigger an automatic retry.
    package func publish(_ record: ReleaseRecord, draft: Campaign, video: URL, account: PublishingAccount) async -> ReleaseRecord {
        var r = record
        guard let provider = r.outlet.provider, r.state == .checking, r.requestID.isEmpty else { return r }
        var mayHaveSent = false
        do {
            if provider == .kuaishou {
                let cover = try await Self.cover(video)
                let token = try await kuaishouUpload(account,video:video)
                mayHaveSent = true
                let boundary = UUID().uuidString
                var req = try kuaishouRequest(account,"photo/publish",token:token)
                req.setValue("multipart/form-data; boundary=" + boundary,forHTTPHeaderField:"Content-Type")
                var data = Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"caption\"\r\n\r\n\(draft.copy)\r\n".utf8)
                data.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"cover\"; filename=\"cover.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".utf8))
                data.append(cover)
                data.append(Data("\r\n--\(boundary)--\r\n".utf8))
                req.httpBody = data
                let response = try await ks(req)
                guard let info = response["video_info"] as? Object,let id = info["photo_id"] as? String,!id.isEmpty else { throw ClientError("请核实快手回执。") }
                r.remoteID = id
                r.state = .submitted
                r.note = "异步审核，发布后请登记作品链接。"
            } else if provider == .douyin {
                let upload = try await call(.douyin, account, "upload_video", video: video)
                guard let id = (upload["video"] as? Object)?["video_id"] as? String, !id.isEmpty else { throw Refused(message: "未取得抖音视频编号。") }
                mayHaveSent = true
                let body = try await call(.douyin, account, "create_video", json: try JSONEncoder().encode(["video_id":id,"text":draft.copy]))
                guard let item = body["item_id"] as? String, !item.isEmpty else { throw ClientError("请核实抖音回执。") }
                r.remoteID = item
                r.state = .submitted
                r.note = "审核通过后填入作品链接。"
            } else {
                let fields = [("user",account.profile),("platform[]",r.outlet.rawValue),
                              ("title",r.outlet == .youtube ? draft.title : draft.copy),
                              ("description",r.outlet == .youtube ? draft.caption : draft.copy),
                              ("request_id",r.id.uuidString),("async_upload","true")]
                mayHaveSent = true
                let response = try await call(.overseas, account, "upload", video: video, fields: fields)
                guard let id = response["request_id"] as? String, Self.validID(id) else { throw ClientError("无请求编号。") }
                r.requestID = id
                r.state = .queued
            }
        } catch let error as Refused {
            r.state = .rejected
            r.note = error.message
        } catch {
            r.state = mayHaveSent ? .checking : .rejected
            r.note = mayHaveSent ? "未收到完整回执，先核实再操作。" : "上传失败，请检查素材和网络。"
        }
        return r
    }

    private static func cover(_ video: URL) async throws -> Data {
        let generator = AVAssetImageGenerator(asset:AVURLAsset(url:video))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width:1280,height:1280)
        let image = try await generator.image(at:.zero).image
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data,"public.jpeg" as CFString,1,nil) else { throw ClientError("无法创建封面。") }
        CGImageDestinationAddImage(dest,image,nil)
        guard CGImageDestinationFinalize(dest) else { throw ClientError("无法写入封面。") }
        return data as Data
    }

    private func kuaishouRequest(_ entry: PublishingAccount,_ path: String,token: String? = nil) throws -> URLRequest {
        var parts = URLComponents(string:"https://open.kuaishou.com/openapi/" + path)!
        var args = [URLQueryItem(name:"app_id",value:entry.profile),URLQueryItem(name:"access_token",value:entry.secret)]
        if let token { args.append(URLQueryItem(name:"upload_token",value:token)) }
        parts.queryItems = args
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of:"+",with:"%2B")
        guard let url = parts.url else { throw ClientError("请检查快手授权。") }
        var request = URLRequest(url:url,timeoutInterval:60)
        request.httpMethod = path == "user_info" ? "GET" : "POST"
        return request
    }

    private func ks(_ request: URLRequest) async throws -> Object {
        let (raw,status) = try await transport(request,nil)
        guard status == 200,let root = try? JSONSerialization.jsonObject(with:raw) as? Object,
              let code = root["result"] as? Int else { throw ClientError("快手没有返回有效结果。") }
        guard code == 1 else { throw Refused(message:"快手返回 \(code)，请检查授权和视频规格。") }
        return root
    }
    package func kuaishouName(_ account: PublishingAccount) async throws -> String {
        let result = try await ks(kuaishouRequest(account,"user_info"))
        guard let info = result["user_info"] as? Object,let name = info["name"] as? String,!name.isEmpty else { throw ClientError("未查到快手账号。") }
        return name + " · " + account.profile
    }

    private func kuaishouUpload(_ account: PublishingAccount,video: URL) async throws -> String {
        let response = try await ks(kuaishouRequest(account,"photo/start_upload"))
        guard let token = response["upload_token"] as? String,Self.validID(token),
              let domain = response["endpoint"] as? String,
              domain.range(of:#"^[a-zA-Z0-9.-]+\.(gifshow|kuaishou|kwai|ksapisrv)\.com$"#,options:.regularExpression) != nil,
              let base = URL(string:"https://" + domain + "/api/upload/") else { throw Refused(message:"没有获得受信任的快手上传地址。") }
        // Only the short-lived upload ticket, never the creator's OAuth token, goes to this host.
        let file = try FileHandle(forReadingFrom:video)
        defer { try? file.close() }
        var index = 0
        while let data = try file.read(upToCount:4*1024*1024), !data.isEmpty {
            let url = base.appendingPathComponent("fragment").appending(queryItems:[
                .init(name:"upload_token",value:token),.init(name:"fragment_id",value:String(index))])
            var req = URLRequest(url:url,timeoutInterval:180)
            req.httpMethod = "POST"
            req.httpBody = data
            req.setValue("application/octet-stream",forHTTPHeaderField:"Content-Type")
            _ = try await ks(req)
            index += 1
        }
        guard index > 0 else { throw Refused(message:"成片为空。") }
        let url = base.appendingPathComponent("complete").appending(queryItems:[
            .init(name:"upload_token",value:token),.init(name:"fragment_count",value:String(index))])
        var req = URLRequest(url:url)
        req.httpMethod = "POST"
        _ = try await ks(req)
        return token
    }

    private static func validID(_ id: String) -> Bool {
        (1...150).contains(id.count) && id.utf8.allSatisfy { (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }
    }

    package func refresh(_ record: ReleaseRecord, account: PublishingAccount) async throws -> ReleaseRecord {
        var r = record
        let key = r.requestID.isEmpty ? r.id.uuidString : r.requestID
        guard r.outlet.provider == .overseas, Self.validID(key) else { throw ClientError("请到创作中心查看。") }
        if r.state != .published {
            let response = try await call(.overseas, account, "uploadposts/status?request_id=" + key)
            guard let result = (response["results"] as? [Object])?.first(where: { $0["platform"] as? String == r.outlet.rawValue }),
                  let success = result["success"] as? Bool else {
                r.note = "平台尚无确定结果，请稍后刷新或核实。"
                return r
            }
            guard ["completed","failed"].contains(response["status"] as? String ?? "") else { return r }
            if !success || result["skipped"] as? Bool == true {
                r.state = .rejected
                r.note = "未发布，请检查绑定和平台后台。"
                return r
            }
            let message = (result["message"] as? String ?? "").lowercased()
            guard !["queued","pending","processing"].contains(message) else { return r }
            r.state = .published
            r.note = ""
            r.requestID = key
            if let url = Self.link(result) { r.link = url }
            return r
        }
        let response = try await call(.overseas, account, "uploadposts/post-analytics/" + key)
        guard let platforms = response["platforms"] as? Object, let item = platforms[r.outlet.rawValue] as? Object,
              item["success"] as? Bool == true, let data = item["post_metrics"] as? Object else { throw ClientError("暂未取得作品数据，请检查账号权限或手工录入。") }
        if let url = Self.link(item) { r.link = url }
        func num(_ name: String) -> Int? {
            guard let n = data[name] as? Int, n >= 0, n < 1_000_000_000_000 else { return nil }
            return n
        }
        var metrics = Reach()
        metrics.views = num("views")
        metrics.likes = num("likes")
        metrics.comments = num("comments") ?? num("replies")
        metrics.shares = num("shares") ?? num("reposts")
        guard metrics != Reach() else { throw ClientError("暂无可用指标。") }
        metrics.spent = r.reach.spent
        metrics.updated = Date()
        metrics.imported = true
        r.reach = metrics
        return r
    }
    private static func link(_ data: Object) -> String? {
        guard let raw = (data["post_url"] ?? data["url"]) as? String, let url = URL(string: raw),
              url.scheme == "https", url.host != nil, url.user == nil, url.password == nil else { return nil }
        return raw
    }
}
