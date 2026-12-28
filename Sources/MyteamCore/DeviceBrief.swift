import Foundation

/// What Myteam already knows about the machines a task talks about, handed to the member with the task
/// so that it never has to ask the owner which address or login to use. Never holds a password or key.
public struct DeviceBrief: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public let name: String
        /// "10.0.0.2" or "10.0.0.2:2222".
        public let place: String
        public let user: String
        public let system: String
        public let gpu: String
        /// Path or alias of an already-approved key, never its contents.
        public let key: String
        public let alias: String
        /// A password for this login is sealed in Myteam's vault. Only the fixed device check can use it.
        public let password: Bool
        /// Not on the 设备 page yet: only the address the owner wrote.
        public let registered: Bool

        public var host: String { place.split(separator: ":").first.map(String.init) ?? place }
        public var port: String { place.split(separator: ":").dropFirst().first.map(String.init) ?? "22" }
        public var endpoint: String { (user.isEmpty ? "" : user + "@") + host + ":" + port }
        /// A member with a shell can log in on its own, without a password.
        public var keyLogin: Bool { !key.isEmpty || !alias.isEmpty }
    }

    public let entries: [Entry]
    public var isEmpty: Bool { entries.isEmpty }

    /// Asks for a machine in general: a GPU or device check without naming one.
    static var generalAsk: Regex<Substring> { #/(?i)显卡|gpu|nvidia|a800|a100|h100|4090|训练机|服务器|设备检查|算力/# }
    static var address: Regex<(Substring, Substring?, Substring, Substring?)> { #/(?:([A-Za-z_][A-Za-z0-9._-]{0,31})@)?((?:\d{1,3}\.){3}\d{1,3})(?::(\d{1,5}))?/# }

    /// The machines this task means. An address wins over a name; a general GPU ask lists the GPU machines.
    public static func make(task: String, cards: [DeviceCard], credentials: [Credential]) -> DeviceBrief {
        var picked: [(DeviceCard?, place: String, user: String)] = []
        func add(_ card: DeviceCard?, place: String, user: String) {
            if !picked.contains(where: { $0.place == place && ($0.0?.id == card?.id) }) { picked.append((card, place, user)) }
        }
        // `ssh -p 2222 dev@198.51.100.15` names the port before the address.
        let flagPorts = task.matches(of: #/-p\s*(\d{1,5})\s+(?:[A-Za-z_][A-Za-z0-9._-]{0,31}@)?((?:\d{1,3}\.){3}\d{1,3})/#)
            .reduce(into: [String: [String]]()) { $0[String($1.2), default: []].append(String($1.1)) }
        var seenFlag: [String: Int] = [:]
        for match in task.matches(of: address) {
            let host = String(match.2)
            guard host.split(separator: ".").allSatisfy({ (Int($0) ?? 256) < 256 }) else { continue }
            var port = match.3.map(String.init) ?? ""
            if port.isEmpty, let ports = flagPorts[host] {
                let i = seenFlag[host, default: 0]
                if i < ports.count { port = ports[i]; seenFlag[host] = i + 1 }
            }
            let user = match.1.map(String.init) ?? ""
            let place = host + (port.isEmpty || port == "22" ? "" : ":" + port)
            let same = cards.filter { $0.places.contains { $0 == host || $0.hasPrefix(host + ":") } }
            let exact = same.filter { $0.places.contains(place) }
            let found = port.isEmpty ? same : exact
            if found.isEmpty { add(nil, place: place, user: user) }
            for card in found { add(card, place: card.places.first { $0 == place || $0.hasPrefix(host + ":") || $0 == host } ?? place, user: user) }
        }
        let lower = task.lowercased()
        for card in cards where !picked.contains(where: { $0.0?.id == card.id }) {
            let names = ([card.name.lowercased()] + card.names).filter { $0.count >= 3 }
            if names.contains(where: lower.contains), let place = card.places.first { add(card, place: place, user: "") }
        }
        if picked.isEmpty, task.contains(generalAsk) {
            for card in cards where !(card["显卡"] + card["配置"] + card["用途"]).isEmpty &&
                (card["显卡"] + card["配置"] + card["用途"]).contains(generalAsk) {
                if let place = card.places.first { add(card, place: place, user: "") }
            }
        }
        let entries = picked.prefix(6).map { card, place, user in
            entry(card, place: place, user: user, credentials: credentials)
        }
        return DeviceBrief(entries: Array(entries))
    }

    /// The login to use: the one the owner wrote, the last one that worked, the card's first, then a kept password's.
    static func entry(_ card: DeviceCard?, place: String, user written: String, credentials: [Credential]) -> Entry {
        let host = place.split(separator: ":").first.map(String.init) ?? place
        let port = place.split(separator: ":").dropFirst().first.map(String.init) ?? ""
        let here = credentials.filter { $0.kind == .password && ($0.state == .kept || $0.state == .found) &&
            $0.host.lowercased() == host && ($0.port.isEmpty || $0.port == "22" ? "" : $0.port) == (port == "22" ? "" : port) }
            .sorted { ($0.state == .kept ? 0 : 1, -($0.seen ?? .distantPast).timeIntervalSince1970) < ($1.state == .kept ? 0 : 1, -($1.seen ?? .distantPast).timeIntervalSince1970) }
        let last = card.map { lastGood($0, place: place) } ?? ""
        let listed = card?["登录名"].split { "、,，".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } ?? []
        let user = [written, last, listed.first ?? "", here.first(where: { !$0.user.isEmpty })?.user ?? ""].first { !$0.isEmpty } ?? ""
        let keys = card?.keys ?? []
        let key = keys.first { !SessionCatalog.holdsSecret($0) && !$0.contains("PRIVATE KEY") } ?? ""
        return Entry(name: card?.name ?? host, place: place, user: safe(user), system: safe(card?["系统"] ?? ""),
                     gpu: safe(card.map { $0["显卡"].isEmpty ? $0["配置"] : $0["显卡"] } ?? ""),
                     key: safe(key), alias: safe(card?.names.first ?? ""),
                     password: here.contains { $0.user == user || $0.user.isEmpty }, registered: card != nil)
    }

    /// "上次成功：dev@198.51.100.15:2222 · 2026-12-26" names the user for that address.
    static func lastGood(_ card: DeviceCard, place: String) -> String {
        for item in card["上次成功"].split(separator: "、") {
            let endpoint = item.split(separator: " ").first.map(String.init) ?? ""
            guard let at = endpoint.firstIndex(of: "@") else { continue }
            let rest = endpoint[endpoint.index(after: at)...]
            let target = rest.hasSuffix(":22") ? String(rest.dropLast(3)) : String(rest)
            if target.lowercased() == place { return String(endpoint[..<at]) }
        }
        return ""
    }

    private static func safe(_ value: String) -> String {
        let one = value.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return SessionCatalog.holdsSecret(one) || one.contains("PRIVATE KEY") ? "" : String(one.prefix(120))
    }

    /// The lines given to the member. `shell`: it can run ssh itself with an approved key.
    public func text(shell: Bool, deviceCheck: Bool, macSSH: Bool = false) -> String {
        guard !entries.isEmpty else { return "" }
        let lines = entries.map { item -> String in
            var parts = ["地址 \(item.place)", "SSH 用户 \(item.user.isEmpty ? "未登记" : item.user)"]
            if !item.system.isEmpty { parts.append("系统 \(item.system)") }
            if !item.gpu.isEmpty { parts.append("显卡 \(item.gpu)") }
            let connect: String
            if macSSH {
                connect = "用 myteam_ssh 核对用户指定的地址或 Mac 别名" + (item.alias.isEmpty ? "" : "（登记别名 " + item.alias + "）")
            } else if item.keyLogin && shell {
                connect = !item.alias.isEmpty ? "ssh \(item.alias)" + (item.key.isEmpty ? "" : "（已批准钥匙 \(item.key)）")
                    : "ssh -i \(item.key) -p \(item.port) \(item.user.isEmpty ? "" : item.user + "@")\(item.host)"
            } else if item.password && deviceCheck && !item.user.isEmpty {
                connect = "密码存在 Myteam 里，你看不到；需要时申请「设备检查 \(item.endpoint) 显卡状态」等检查，由 Myteam 登录"
            } else if item.keyLogin {
                connect = "有已批准钥匙，但你这次不能运行 ssh；用户已在派单前知晓，说明缺口即可"
            } else {
                connect = "Myteam 没有这台的钥匙或密码，登录不了就在结论里说明"
            }
            parts.append("连接：" + connect)
            return "- \(item.name)\(item.registered ? "" : "（设备页未登记）")：" + parts.joined(separator: " · ")
        }
        let text = "【设备简报 · Myteam 已登记，直接使用】\n" + lines.joined(separator: "\n") +
            "\n用上面的地址和登录名，不要再问用户用哪个账号或地址；只有简报写着未登记且确实无法判断时才问一次。不要索要、猜测或复述密码和私钥。\n"
        return SessionCatalog.holdsSecret(text) ? "" : text
    }
}

/// When the owner answers which login a machine uses, that answer is written on the machine's card,
/// so the same question never comes back.
public enum LoginMemory {
    static var asksLogin: Regex<Substring> { #/(?i)登录名|用户名|登录账号|ssh\s*用户|ssh\s*账号|哪个用户|哪个账号|login|username/# }

    /// The address a question about a login was about.
    public static func place(asking question: String) -> String? {
        guard question.contains(asksLogin), let match = question.firstMatch(of: DeviceBrief.address) else { return nil }
        let host = String(match.2), port = match.3.map(String.init) ?? ""
        return host + (port.isEmpty || port == "22" ? "" : ":" + port)
    }

    /// A bare login such as "devuser" or "用户名是 devuser". Sentences are not logins.
    public static func user(from answer: String) -> String? {
        var text = answer.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        for prefix in ["登录名是", "用户名是", "登录名", "用户名", "账号是", "账号", "用户是", "就是", "是", "用"] where text.hasPrefix(prefix) {
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "：:")))
            break
        }
        guard text.wholeMatch(of: #/[a-z_][a-z0-9._-]{0,31}/#) != nil, !["ok", "yes", "no"].contains(text) else { return nil }
        return text
    }

    /// Writes the login first on the card for that address, or adds a card. Returns the card's file.
    @discardableResult
    public static func remember(user: String, place: String, in project: URL) throws -> URL {
        let cards = DeviceCard.load(project)
        let card = cards.first { $0.places.contains(place) }
        if let card {
            let now = card["登录名"].split { "、,，".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && $0 != user }
            let text = card.setting("登录名", ([user] + now).joined(separator: "、"))
            try Data(text.utf8).write(to: card.file, options: .atomic)
            return card.file
        }
        let root = project.appendingPathComponent(DeviceCard.folder)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let ignore = root.appendingPathComponent(".gitignore")
        if !FileManager.default.fileExists(atPath: ignore.path) { try Data("*\n".utf8).write(to: ignore, options: .withoutOverwriting) }
        let base = place.map { "/:\\".contains($0) ? "-" : $0 }.map(String.init).joined()
        var file = root.appendingPathComponent(base + ".md"), n = 2
        while FileManager.default.fileExists(atPath: file.path) { file = root.appendingPathComponent("\(base) \(n).md"); n += 1 }
        let text = """
            # \(place)

            - 用途：
            - 状态：待确认
            - 地址：\(place)
            - 登录名：\(user)
            - 连接名：
            - 钥匙：

            ## 运维记录

            """
        try Data(text.utf8).write(to: file, options: .withoutOverwriting)
        return file
    }

    /// A check went through: next time this login is picked first for that address.
    public static func succeeded(_ request: DeviceRequest, in project: URL, on day: Date = Date()) throws {
        let place = request.host + (request.port == 22 ? "" : ":\(request.port)")
        guard let card = DeviceCard.load(project).first(where: { $0.places.contains(place) }) else {
            try remember(user: request.user, place: place, in: project)
            return try succeeded(request, in: project, on: day)
        }
        let date = day.formatted(.iso8601.year().month().day())
        let others = card["上次成功"].split(separator: "、").map { $0.trimmingCharacters(in: .whitespaces) }.filter { item in
            guard let endpoint = item.split(separator: " ").first, let at = endpoint.firstIndex(of: "@") else { return false }
            let target = endpoint[endpoint.index(after: at)...]
            return (target.hasSuffix(":22") ? String(target.dropLast(3)) : String(target)) != place
        }
        let entry = "\(request.user)@\(place) \(date)"
        try Data(card.setting("上次成功", ([entry] + others).prefix(4).joined(separator: "、")).utf8).write(to: card.file, options: .atomic)
    }
}
