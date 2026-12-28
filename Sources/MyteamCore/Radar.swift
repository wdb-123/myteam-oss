import Foundation

/// Someone who said in public that they need what the team sells. Only what anybody can see on the page is kept:
/// the link, the public name, a short excerpt and why it looks like a lead. Personal phone numbers and chat IDs never are.
public struct Lead: Identifiable, Equatable, Codable, Sendable {
    public enum Status: String, Codable, Sendable { case open, added, ignored }
    public let id: UUID
    public let found: Date
    public var platform: String
    public var link: String
    /// Public nickname, or the company's name.
    public var name: String
    public var excerpt: String
    /// 0–100, how likely they are to pay.
    public var score: Int
    public var reason: String
    /// A company may be reached through what it publishes for business: its website, page or business email.
    public var company: Bool
    public var contact: String?
    /// Drafted by sales. The user posts it on the platform themselves.
    public var reply: String?
    public var status = Status.open
    public var customer: UUID?

    public init(link: String, platform: String = "", name: String = "", excerpt: String = "", score: Int = 0, reason: String = "",
                company: Bool = false, contact: String? = nil, found: Date = Date()) {
        id = UUID()
        (self.found, self.link, self.name, self.excerpt, self.score, self.reason, self.company) = (found, link, name, excerpt, score, reason, company)
        self.platform = platform.isEmpty ? Radar.platform(of: link) : platform
        self.contact = contact
    }
}

/// Finds people who ask in public for what the team sells and hands them to the user. Nothing is sent on anyone's behalf.
public struct Radar: Equatable, Codable, Sendable {
    public var keywords: [String] = []
    public var excluded: [String] = []
    public var leads: [Lead] = []
    /// The daily sweep of versions before batch search, among the routines. Saving the radar settings retires it.
    public var routine: UUID?
    /// Search terms sales tuned after reading results. Searched together with the user's keywords.
    public var queries: [String]?
    /// Automatic: sales picks the terms, Myteam searches every day from 9:00 and again after sales tunes them.
    public var daily: Bool?
    /// When the last batch search finished. The next one only looks at what came after.
    public var searched: Date?
    /// Rounds searched on the day of `searched`, the 9:00 one included.
    public var rounds: Int?
    /// When sales last changed the terms, and when it was last asked to come up with them.
    public var tuned: Date?
    public var planned: Date?
    /// Sources sales asked for that still need a key, with its reason.
    public var wanted: [String: String]?
    public init() {}

    /// Ignored and added links stay as long as there is room, so the same post does not come back.
    public static let limit = 300
    static let excerptLimit = 240
    public static let notice = "只记录公开内容的链接、公开昵称和摘录，不收集个人手机号、微信号等联系方式；只用公开搜索和你粘贴的链接，不登录抓取；回复由你本人在平台上发出，Myteam 不会私信或群发。"

    public var open: [Lead] { leads.filter { $0.status == .open }.sorted { ($1.score, $1.found) < ($0.score, $0.found) } }

    // MARK: Privacy

    private static let hidden = "〔联系方式已隐去〕"
    /// Removes what would let somebody contact a person outside the platform. Applied to everything a member writes in.
    public static func scrub(_ text: String, keepEmail: Bool = false) -> String {
        var text = text
        let handle = #"(?i)(微信号?|威信|薇信|v信|vx|wx|weixin|wechat|qq号?|扣扣|电话|手机号?|tel|whatsapp|telegram|tg)\s*[:：号]?\s*[A-Za-z0-9][A-Za-z0-9_\-+]{4,}"#
        text = text.replacingOccurrences(of: handle, with: "$1" + hidden, options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?:\+?86[-\s]?)?1[3-9]\d(?:[-\s]?\d{4}){2}"#, with: hidden, options: .regularExpression)
        text = text.replacingOccurrences(of: #"(?<!\d)(?:0\d{2,3}-\d{7,8}|\d{8,})(?!\d)"#, with: hidden, options: .regularExpression)
        if !keepEmail { text = text.replacingOccurrences(of: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#, with: hidden, options: .regularExpression) }
        return text
    }

    /// A company's public website or business email. A phone number or a chat ID is refused.
    static func publicContact(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        if let url = URL(string: text), url.scheme == "https" || url.scheme == "http", url.host?.contains(".") == true { return text }
        if text.wholeMatch(of: /[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}/) != nil { return text }
        return nil
    }

    // MARK: Links

    /// The same post with or without tracking fragments and a trailing slash.
    public static func key(_ link: String) -> String? {
        guard var parts = URLComponents(string: link.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = parts.host?.lowercased(), host.contains(".") else { return nil }
        parts.fragment = nil
        parts.queryItems = parts.queryItems?.filter { !($0.name.hasPrefix("utm_") || ["spm", "share_source", "xsec_source", "from"].contains($0.name)) }
        if parts.queryItems?.isEmpty == true { parts.queryItems = nil }
        var path = parts.path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host) + path + (parts.query.map { "?" + $0 } ?? "")
    }

    public static func platform(of link: String) -> String {
        let host = URL(string: link)?.host?.lowercased() ?? ""
        let known: [(String, String)] = [("xiaohongshu", "小红书"), ("xhslink", "小红书"), ("zhihu", "知乎"), ("bilibili", "B站"), ("b23.tv", "B站"),
                                         ("weibo", "微博"), ("douyin", "抖音"), ("v2ex", "V2EX"), ("douban", "豆瓣"), ("tieba", "贴吧"),
                                         ("ycombinator", "Hacker News"), ("reddit", "Reddit"), ("twitter", "X"), ("x.com", "X"), ("github", "GitHub")]
        return known.first { host.contains($0.0) }?.1 ?? (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host)
    }

    // MARK: Filing

    /// Enters what sales found. Returns how many leads are new and how many got a reply draft.
    mutating func file(_ fields: [String: String], now: Date = Date()) -> (added: Bool, drafted: Bool) {
        guard let link = fields["链接"], let key = Self.key(link) else { return (false, false) }
        let company = fields["类型"].map { $0.contains("公司") || $0.contains("企业") || $0.contains("机构") } ?? false
        func clean(_ label: String, _ limit: Int) -> String {
            String(Self.scrub(fields[label] ?? "", keepEmail: false).prefix(limit))
        }
        if let i = leads.firstIndex(where: { Self.key($0.link) == key }) {
            // Known: only a draft or a better reason is taken, and nothing the user decided changes.
            var drafted = false
            if let reply = fields["回复草稿"], !reply.isEmpty { leads[i].reply = String(Self.scrub(reply).prefix(1_000)); drafted = true }
            if leads[i].status == .open {
                if let score = Self.score(fields["评分"]) { leads[i].score = score }
                if fields["理由"] != nil { leads[i].reason = clean("理由", 200) }
            }
            return (false, drafted)
        }
        let excerpt = clean("摘录", Self.excerptLimit)
        guard !excerpt.isEmpty || fields["理由"] != nil else { return (false, false) }
        let words = excerpt + " " + (fields["理由"] ?? "")
        guard !excluded.contains(where: { !$0.isEmpty && words.localizedCaseInsensitiveContains($0) }) else { return (false, false) }
        var lead = Lead(link: link.trimmingCharacters(in: .whitespacesAndNewlines), platform: fields["平台"].map { String($0.prefix(20)) } ?? "",
                        name: clean("昵称", 60), excerpt: excerpt, score: Self.score(fields["评分"]) ?? 0, reason: clean("理由", 200),
                        company: company, contact: company ? Self.publicContact(fields["公开商务联系"]) : nil, found: now)
        if let reply = fields["回复草稿"], !reply.isEmpty { lead.reply = String(Self.scrub(reply).prefix(1_000)) }
        leads.append(lead)
        trim()
        return (true, lead.reply != nil)
    }

    static func score(_ text: String?) -> Int? {
        guard let match = text?.firstMatch(of: /\d{1,3}/), let value = Int(match.output) else { return nil }
        return min(100, max(0, value))
    }

    /// Open leads stay; the oldest settled ones go first.
    mutating func trim() {
        guard leads.count > Self.limit else { return }
        let settled = leads.filter { $0.status != .open }.sorted { $0.found < $1.found }.prefix(leads.count - Self.limit).map(\.id)
        leads.removeAll { settled.contains($0.id) }
        if leads.count > Self.limit {
            let low = leads.sorted { ($0.score, $0.found) < ($1.score, $1.found) }.prefix(leads.count - Self.limit).map(\.id)
            leads.removeAll { low.contains($0.id) }
        }
    }

    public mutating func ignore(_ id: UUID) {
        if let i = leads.firstIndex(where: { $0.id == id }) { leads[i].status = .ignored }
    }

    /// At most this many search terms: the ones sales added first, then the user's keywords.
    public static let termLimit = 20
    /// Sources the radar can ask the user to open. YouTube videos are no leads.
    public static let openable: [CollectRequest.Source] = [.web, .github]

    /// Sales asked for a source. Only one the radar can open is kept; the page hides it once it has a key.
    mutating func want(_ fields: [String: String]) -> Bool {
        let name = (fields["来源"] ?? "").lowercased()
        guard let source = Self.openable.first(where: { name.contains($0.rawValue.lowercased()) || name.contains($0.short) || ($0 == .web && name.contains("brave")) }) else { return false }
        let reason = String(Self.scrub(fields["理由"] ?? "").prefix(160))
        var list = wanted ?? [:]
        guard list[source.rawValue] != reason else { return false }
        list[source.rawValue] = reason
        wanted = list
        return true
    }

    /// What sales wrote after reading the results: terms to add and terms that only brought noise.
    mutating func tune(_ fields: [String: String]) -> Bool {
        let added = Self.words(fields["加入"] ?? ""), dropped = Set(Self.words(fields["去掉"] ?? "").map { $0.lowercased() })
        guard !added.isEmpty || !dropped.isEmpty else { return false }
        var seen = Set<String>()
        let next = (added + (queries ?? [])).filter { !dropped.contains($0.lowercased()) && seen.insert($0.lowercased()).inserted }.prefix(Self.termLimit).map { $0 }
        guard next != (queries ?? []) else { return false }
        queries = next
        tuned = Date()
        return true
    }

    /// Keywords as the user typed them, one per comma or line. A search term in English easily needs 60 characters.
    public static func words(_ text: String) -> [String] {
        var seen = Set<String>()
        return text.components(separatedBy: CharacterSet(charactersIn: ",，、;；\n")).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }.prefix(30).map { String($0.prefix(60)) }
    }
}
