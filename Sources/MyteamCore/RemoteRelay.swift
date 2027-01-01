import CryptoKit
import Foundation

/// 手机遥控：这台 Mac 和用户手机之间的加密与转发。服务端见 website/server 的「手机遥控」。
///
/// 两端用同一个邮箱登录后各登记一把 P-256 公钥，手机申请连接、Mac 上确认。之后的任务和回复
/// 用双方公钥协商出的密钥加密，官网服务器只转发密文，看不到内容。
/// 手机网页用浏览器的 WebCrypto 实现同一套算法，改动这里的任何一步都要两边一起改：
///   密钥  = HKDF-SHA256(ECDH 共享值, salt "myteam-remote-v1", info "<Mac 编号>|<手机编号>")，32 字节
///   密文  = base64(12 字节随机数 ‖ AES-256-GCM 密文 ‖ 16 字节校验)，附加数据 "<发送方编号>><接收方编号>"
///   确认码 = SHA-256("myteam-remote-code-v1" ‖ Mac 公钥 ‖ 手机公钥) 前 4 字节按大端取整，模 1000000
public struct RemoteDevice: Sendable, Equatable, Identifiable {
    public enum Link: String, Sendable { case none, pending, approved }
    public let id: String
    public let isMac: Bool
    public let name: String
    public let publicKey: String
    public let online: Bool
    public let link: Link
    public let isSelf: Bool

    init?(_ object: [String: Any]) {
        guard let id = object["id"] as? String, let kind = object["kind"] as? String, let key = object["publicKey"] as? String else { return nil }
        self.id = id
        isMac = kind == "mac"
        name = object["name"] as? String ?? ""
        publicKey = key
        online = object["online"] as? Bool ?? false
        link = Link(rawValue: object["link"] as? String ?? "") ?? .none
        isSelf = object["self"] as? Bool ?? false
    }
}

public struct RemoteInbound: Sendable, Equatable {
    public let id: Int
    public let from: String
    public let body: String
    public init(id: Int, from: String, body: String) {
        self.id = id; self.from = from; self.body = body
    }
}

/// 加密前的内容。字段按类型取用，没用到的留空。
public struct RemotePacket: Codable, Sendable, Equatable {
    public struct Member: Codable, Sendable, Equatable {
        public let id: String
        public let name: String
        public let job: String
        public let busy: Bool
        public var avatar: Int?
        public init(id: String, name: String, job: String, busy: Bool, avatar: Int? = nil) {
            self.avatar = avatar
            self.id = id; self.name = name; self.job = job; self.busy = busy
        }
    }
    /// 员工干活时的一步：k 是种类（say、read、search、edit、run、tool），x 是这一步的说明。
    public struct Step: Codable, Sendable, Equatable {
        public let k: String
        public let x: String
        public init(k: String, x: String) { self.k = k; self.x = x }
    }
    /// 员工停下来等用户决定的一个问题。
    public struct Ask: Codable, Sendable, Equatable {
        public let id: String
        public let member: String
        public let name: String
        public let text: String
        public let options: [String]
        public init(id: String, member: String, name: String, text: String, options: [String]) {
            self.id = id; self.member = member; self.name = name; self.text = text; self.options = options
        }
    }
    /// 消息里的一张图或一段视频。k 是 image 或 video。
    public struct Media: Codable, Sendable, Equatable {
        public let k: String
        public let name: String
        public init(k: String, name: String) { self.k = k; self.name = name }
    }
    /// 对话记录里的一条。r 是种类：u（用户说的）、m（员工的回复）、d（分给了谁）、c（秘书说需要补充）。
    /// m 是员工编号，who 是显示的名字，ts 是毫秒时间（只有用户消息有）。
    public struct Item: Codable, Sendable, Equatable {
        public let id: String
        public let r: String
        public var m: String?
        public var who: String?
        public let x: String
        public var ts: Double?
        public var avatar: Int?
        public var document: String?
        /// nil means an older Mac. Empty means the run is no longer retryable.
        public var retryRun: String?
        public var paperTopic: String?
        public var paperAuthor: String?
        /// Characters in the Mac's Chinese 解读 of this paper. nil when there is none or the Mac is older.
        /// The phone fetches it with document(ev: "paper-reading-" + paper id).
        public var paperReading: Int?
        /// Pictures and videos in this message, in order. The phone fetches one with media(ev: id, n: index).
        public var media: [Media]?
        public init(id: String, r: String, m: String? = nil, who: String? = nil, x: String, ts: Double? = nil, avatar: Int? = nil, document: String? = nil, media: [Media]? = nil) {
            self.avatar = avatar; self.document = document; self.media = media
            self.id = id; self.r = r; self.m = m; self.who = who; self.x = x; self.ts = ts
        }
    }
    public var v = 1
    /// hello（手机问有哪些员工）、roster（Mac 回员工列表）、task（手机派活）、
    /// accepted（已交给员工）、reply（员工的回复）、error（没办成，附原因）、
    /// steps（任务进行中的最近几步，n 是总步数）、asks（当前所有等用户决定的问题，整份替换）、
    /// answer（手机回答一个问题：ask 是问题编号，text 是回答，id 是这次回答的编号，之后的 accepted、reply、error 带回它）、
    /// history（手机要一段对话记录：member 是员工编号，空串是群聊；before 是已有最早一条的编号，不带就是最新一页）、
    /// page（Mac 回这一页：items 从旧到新，more 表示更早还有）、changed（对话有新内容，手机该重新要一页）、
    /// route（群聊里的话秘书建议交给 member，等手机确认；text 是原话）。
    /// task 的 member 是空串时发到群聊，由 Mac 按分工规则分派。accepted 的 ev 是这句话在对话记录里的编号。
    public var t: String
    /// 任务编号，由手机生成。accepted、reply、error、steps 带回同一个编号。
    public var id: String?
    public var ts: Double
    public var member: String?
    public var text: String?
    public var members: [Member]?
    public var name: String?
    public var steps: [Step]?
    public var n: Int?
    public var asks: [Ask]?
    public var ask: String?
    public var items: [Item]?
    public var before: String?
    public var more: Bool?
    public var ev: String?
    /// hello from a newer phone, roster from a newer Mac: the Mac pushes the page the phone is viewing
    /// instead of sending changed, and steps carry the reply text written so far.
    public var live: Bool?
    /// steps: reply text written so far. draftAt is the UTF-16 length the phone should already hold;
    /// 0 replaces the whole text, any other value appends when it matches.
    public var draft: String?
    public var draftAt: Int?

    // library → catalog; document → chunk(s). IDs refer to Mac records, never client paths.
    /// Zero-based page requested by a reader. Absent on whole-file transfers.
    public var paperPage: Int?
    public var paperPages: Int?
    public static let chunkSize = 28_000
    public static let documentLimit = 16 * 1024 * 1024
    /// Whole library papers for phones that ask with `paper-v3`. Reports, videos and older phones keep `documentLimit`.
    public static let paperLimit = 200 * 1024 * 1024
    // upload → uploaded: the phone sends a picture or video in chunks before the task that uses it.
    public static let imageUploadLimit = 8 * 1024 * 1024
    public static let videoUploadLimit = 32 * 1024 * 1024
    public static let maxAttachments = 6
    public var bytes: Data?
    public var total: Int?
    public var attachments: [String]?

    public struct Option: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        public init(_ id: String, _ name: String) { self.id = id; self.name = name }
    }
    public struct Provider: Codable, Sendable, Equatable, Identifiable {
        public let id: String
        public let name: String
        public let status: String
        public let enabled: Bool
        public var options: [Option] = []
        public var balances: [String] = []
        public var updated: String?
        public init(id: String, name: String, status: String, enabled: Bool) {
            self.id = id; self.name = name; self.status = status; self.enabled = enabled
        }
    }
    public struct TeamModel: Codable, Sendable, Equatable {
        public let count: Int
        public let engine: String?
        public let modelID: String?
        public let label: String
        public let pending: Int
        public let revision: String
        public init(count: Int, engine: String?, modelID: String?, label: String, pending: Int, revision: String) {
            self.count = count
            self.engine = engine
            self.modelID = modelID
            self.label = label
            self.pending = pending
            self.revision = revision
        }
    }
    /// Requested only from Operations. No prompts or reply text in these rows.
    public struct UsageRow: Codable, Sendable, Equatable, Identifiable {
        public let id, name: String
        public let count, unknown: Int
        public let input, cached, output: Int?
        public let date: Date?
        public let failed: Bool
        public init(id: String, name: String, count: Int, unknown: Int, input: Int?, cached: Int?, output: Int?,
                    date: Date? = nil, failed: Bool = false) {
            self.id = id; self.name = name; self.count = count; self.unknown = unknown
            self.input = input; self.cached = cached; self.output = output
            self.date = date; self.failed = failed
        }
    }
    public var usageRows: [UsageRow]?
    public var usageTotal: UsageRow?
    public var teamModel: TeamModel?
    public var providers: [Provider]?
    public var engine: String?
    public var modelID: String?
    public var desktops: [Option]?
    public var desktopAccess: Bool?
    public var previewOnly: Bool?
    public var screenPermission: Bool?
    public var viewerID: String?
    // Opt in per frame. Older phones expect a single JPEG without offset or total.
    public var highResolution: Bool?
    /// With highResolution: the phone can only show JPEG (Android WebView has no HEIF), so the Mac sends
    /// a still of about 1280 px at quality 0.7 in the same sealed parts.
    public var jpeg: Bool?
    public var supportsVideo: Bool?
    /// One short-lived offer, delivered only in a sealed reply to an approved viewer.
    public struct VideoOffer: Codable, Sendable, Equatable {
        public let addresses: [String]
        public let port: UInt16
        public let secret: Data
        public init(addresses: [String], port: UInt16, secret: Data) {
            self.addresses = addresses
            self.port = port
            self.secret = secret
        }
    }
    public var videoOffer: VideoOffer?
    public static let screenPartSize = 32_000
    public static let screenLimit = screenPartSize * 16

    public init(_ type: String, id: String? = nil, member: String? = nil, text: String? = nil, members: [Member]? = nil, name: String? = nil,
                steps: [Step]? = nil, n: Int? = nil, asks: [Ask]? = nil, ask: String? = nil,
                items: [Item]? = nil, before: String? = nil, more: Bool? = nil, ev: String? = nil) {
        t = type
        self.id = id
        ts = (Date().timeIntervalSince1970 * 1000).rounded()
        self.member = member
        self.text = text
        self.members = members
        self.name = name
        self.steps = steps
        self.n = n
        self.asks = asks
        self.ask = ask
        self.items = items
        self.before = before
        self.more = more
        self.ev = ev
    }
}

public enum RemoteCrypto {
    static let salt = Data("myteam-remote-v1".utf8)
    static let codeLabel = Data("myteam-remote-code-v1".utf8)

    /// 公钥的传输格式：未压缩点（65 字节）的 base64，和浏览器 exportKey("raw") 一致。
    public static func publicKey(of key: P256.KeyAgreement.PrivateKey) -> String {
        key.publicKey.x963Representation.base64EncodedString()
    }

    static func decode(_ publicKey: String) throws -> P256.KeyAgreement.PublicKey {
        guard let data = Data(base64Encoded: publicKey), let key = try? P256.KeyAgreement.PublicKey(x963Representation: data) else {
            throw ClientError("对方设备的密钥格式不对，请在手机上重新连接。")
        }
        return key
    }

    public static func sharedKey(_ mine: P256.KeyAgreement.PrivateKey, peer: String, macID: String, phoneID: String) throws -> SymmetricKey {
        let secret = try mine.sharedSecretFromKeyAgreement(with: decode(peer))
        return secret.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: Data("\(macID)|\(phoneID)".utf8), outputByteCount: 32)
    }

    public static func seal(_ packet: RemotePacket, key: SymmetricKey, from: String, to: String) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .withoutEscapingSlashes
        let plain = try encoder.encode(packet)
        let box = try AES.GCM.seal(plain, using: key, authenticating: Data("\(from)>\(to)".utf8))
        guard let combined = box.combined else { throw ClientError("加密失败。") }
        return combined.base64EncodedString()
    }

    /// 解不开（密钥不对、被改过、发给别人的）一律报错，调用方丢弃这条消息。
    public static func open(_ body: String, key: SymmetricKey, from: String, to: String) throws -> RemotePacket {
        guard let data = Data(base64Encoded: body) else { throw ClientError("消息格式不对。") }
        let plain = try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: Data("\(from)>\(to)".utf8))
        return try JSONDecoder().decode(RemotePacket.self, from: plain)
    }

    /// 配对时两端各自算出、由用户肉眼比对的 6 位数。服务器换掉任何一把公钥，两边的数就对不上。
    public static func confirmationCode(macKey: String, phoneKey: String) -> String? {
        guard let mac = Data(base64Encoded: macKey), let phone = Data(base64Encoded: phoneKey) else { return nil }
        let digest = Array(SHA256.hash(data: codeLabel + mac + phone))
        let number = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) } % 1_000_000
        return String(format: "%06d", number)
    }
}

public enum RemoteFailure: Error, Equatable {
    /// 登录失效，需要重新登录
    case signedOut
    /// 服务器上没有这台设备的登记（被踢掉或登录会话换了）
    case notRegistered
}

/// 转发服务的客户端。用账号的登录令牌，和 AccountAPI 同一个服务器。
public struct RemoteAPI: Sendable {
    public let server: URL
    let token: String
    private let transport: AccountAPI.Transport

    public init(server: URL = AccountAPI.configuredServer, token: String, transport: AccountAPI.Transport? = nil) {
        self.server = server
        self.token = token
        self.transport = transport ?? { request in
            let (data, response) = try await Self.session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        }
    }

    /// One connection kept open for every relay call. A fresh session per call paid a TCP and TLS
    /// handshake each time (0.6–1.7 s to the relay against 0.2 s on an open HTTP/2 connection),
    /// four times for every phone request and its reply. Still no cookies, cache or redirects.
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 120
        return URLSession(configuration: config, delegate: AccountNoForward(), delegateQueue: nil)
    }()

    private func call(_ method: String, _ path: String, query: [URLQueryItem] = [], body: [String: Any]? = nil, timeout: TimeInterval = 15) async throws -> [String: Any] {
        var url = server.appending(path: path)
        if !query.isEmpty { url.append(queryItems: query) }
        var request = URLRequest(url: url, timeoutInterval: timeout)
        request.httpMethod = method
        if !token.isEmpty { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let (data, status): (Data, Int)
        do { (data, status) = try await transport(request) }
        catch is CancellationError { throw CancellationError() }
        catch { throw ClientError("连不上 Myteam 服务，稍后会自动重试。") }
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        if status == 200 { return object }
        if status == 401 { throw RemoteFailure.signedOut }
        if status == 409, object["error"] as? String == "no_device" { throw RemoteFailure.notRegistered }
        throw ClientError(object["message"] as? String ?? "Myteam 服务返回了错误（\(status) \(object["error"] as? String ?? "")）。")
    }

    private static func devices(_ object: [String: Any]) -> [RemoteDevice] {
        (object["devices"] as? [[String: Any]] ?? []).compactMap(RemoteDevice.init)
    }

    /// 获取真实中继签发的一次性配对码。
    public func issueCode() async throws -> String {
        let result = try await call("POST", "api/remote/invite", body: [:])
        guard let code = result["code"] as? String, RemoteInvite.validCode(code) else {
            throw ClientError("未能获取配对码，请重试。")
        }
        return code
    }

    public func cancelCode(_ code: String) async {
        _ = try? await call("POST", "api/remote/invite", body: ["cancel": code])
    }

    public func claim(_ text: String, phoneKey: String) async throws -> (token: String, mac: String, key: String) {
        let code = text.filter { !$0.isWhitespace }
        var body = ["publicKey": phoneKey]
        let invite = RemoteInvite.validCode(code) ? nil : try RemoteInvite.parse(text)
        guard let proof = invite?.code ?? (invite == nil ? code : nil), RemoteInvite.validCode(proof) else {
            throw ClientError("请在 Mac 更新 Myteam，并刷新配对码。")
        }
        body["code"] = proof
        body["mac"] = invite?.mac
        body["macKey"] = invite?.publicKey
        let result = try await call("POST", "api/remote/claim", body: body)
        guard let token = result["token"] as? String, token.hasPrefix("mtpair."),
              let mac = result["mac"] as? String, !mac.isEmpty, let key = result["publicKey"] as? String,
              (try? RemoteCrypto.decode(key)) != nil,
              invite == nil || (invite?.mac == mac && invite?.publicKey == key)
        else { throw ClientError("Mac 身份不匹配，请刷新配对码。") }
        return (token, mac, key)
    }

    public func register(name: String, publicKey: String) async throws -> String {
        try await register(kind: "mac", name: name, publicKey: publicKey)
    }

    public func registerPhone(name: String, publicKey: String) async throws -> String {
        try await register(kind: "phone", name: name, publicKey: publicKey)
    }

    public func requestLink(to mac: String) async throws {
        _ = try await call("POST", "api/remote/links", body: ["id": mac])
    }

    private func register(kind: String, name: String, publicKey: String) async throws -> String {
        let object = try await call("POST", "api/remote/devices", body: ["kind": kind, "name": name, "publicKey": publicKey])
        guard let id = (object["device"] as? [String: Any])?["id"] as? String else { throw ClientError("登记设备失败。") }
        return id
    }

    public func devices() async throws -> [RemoteDevice] {
        Self.devices(try await call("GET", "api/remote/devices"))
    }

    public func approve(_ phone: String) async throws {
        _ = try await call("POST", "api/remote/links/approve", body: ["id": phone])
    }

    /// 解除配对，或拒绝一个连接申请
    public func unlink(_ phone: String) async throws {
        _ = try await call("POST", "api/remote/links/remove", body: ["id": phone])
    }

    /// 从账号里移除一台设备；不传编号就是移除这台 Mac 自己
    public func removeDevice(_ id: String? = nil) async throws {
        _ = try await call("POST", "api/remote/devices/remove", body: id.map { ["id": $0] } ?? [:])
    }

    public func send(_ body: String, to device: String) async throws {
        _ = try await call("POST", "api/remote/messages", body: ["to": device, "body": body])
    }

    /// 取消息。after 是已处理完的最后一条编号（服务器据此删除），wait 是最多挂起的秒数。
    public func poll(after: Int, wait: Int) async throws -> (messages: [RemoteInbound], devices: [RemoteDevice]) {
        let object = try await call("GET", "api/remote/poll",
                                    query: [URLQueryItem(name: "after", value: String(after)), URLQueryItem(name: "wait", value: String(wait))],
                                    timeout: TimeInterval(wait + 15))
        let messages = (object["messages"] as? [[String: Any]] ?? []).compactMap { item -> RemoteInbound? in
            guard let id = item["id"] as? Int, let from = item["from"] as? String, let body = item["body"] as? String else { return nil }
            return RemoteInbound(id: id, from: from, body: body)
        }
        return (messages, Self.devices(object))
    }
}

/// 旧二维码用于同账号选择 Mac。新二维码还带单次配对码，仍须 Mac 确认。
public struct RemoteInvite: Codable, Equatable, Sendable {
    public let mac: String
    public let publicKey: String
    private let expires: Int
    fileprivate let code: String?

    static func validCode(_ value: String) -> Bool {
        value.count == 8 && value.allSatisfy { $0.isASCII && $0.isNumber }
    }

    public init(mac: String, publicKey: String, now: Date = Date(), code: String? = nil) {
        self.code = code
        self.mac = mac
        self.publicKey = publicKey
        expires = Int(now.timeIntervalSince1970) + 120
    }

    public var string: String {
        "myteam-pair-v1:" + ((try? JSONEncoder().encode(self)) ?? Data()).base64EncodedString()
    }

    public static func resolve(_ text: String, devices: [RemoteDevice], now: Date = Date()) throws -> RemoteDevice {
        let invite = try parse(text, now: now)
        guard let peer = devices.first(where: { $0.isMac && $0.id == invite.mac && $0.publicKey == invite.publicKey }) else {
            throw ClientError("没有找到这台 Mac，请确认两端使用同一个 Myteam 账号。")
        }
        return peer
    }

    fileprivate static func parse(_ text: String, now: Date = Date()) throws -> Self {
        let prefix = "myteam-pair-v1:"
        guard text.count <= 1024, text.hasPrefix(prefix),
              let data = Data(base64Encoded: String(text.dropFirst(prefix.count))),
              let invite = try? JSONDecoder().decode(Self.self, from: data),
              (try? RemoteCrypto.decode(invite.publicKey)) != nil else {
            throw ClientError("请扫描 Mac 上 Myteam 账号里的配对二维码。")
        }
        let remaining = Double(invite.expires) - now.timeIntervalSince1970
        guard remaining > 0, remaining <= 150 else { throw ClientError("二维码已过期，请在 Mac 上刷新。") }
        return invite
    }
}

/// Both clients send only the unversioned number, never a download URL or a path.
public enum PaperLink {
    public static func valid(_ id: String) -> Bool {
        id.wholeMatch(of: #/[0-9]{4}\.[0-9]{4,5}/#) != nil
    }
    public static func identifier(_ url: URL) -> String? {
        guard ["http","https"].contains(url.scheme?.lowercased() ?? ""),
              ["arxiv.org","www.arxiv.org","export.arxiv.org"].contains(url.host?.lowercased() ?? ""),
              url.user == nil, url.password == nil, url.port == nil,
              let match = url.path.wholeMatch(of: #/\/(?:abs|pdf|html)\/([0-9]{4}\.[0-9]{4,5})(?:v[0-9]+)?(?:\.pdf)?\/?/#) else { return nil }
        return String(match.1)
    }
}
