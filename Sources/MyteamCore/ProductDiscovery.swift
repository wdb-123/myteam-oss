import Foundation

/// A local index, separate from team approval, revenue, and permission to run jobs.
public struct ProductFile: Identifiable, Codable, Equatable, Sendable {
    public let id: UUID
    public var name: String
    public var summary: String
    public var keys: [String]
    public var initiative: UUID?
    public var localFolders: [String]?
}

public struct ProductSignal: Identifiable, Sendable {
    public let session: String?
    public let key: String
    public let tool: String
    public let date: Date?
    public let action: String
    public var byFolder = false
    public var byReply = false
    public let excerpt: String
    public var id: String { (session ?? "team") + ":" + key }
}

public struct ProductFinding: Identifiable, Sendable {
    public let name: String
    public let signals: [ProductSignal]
    public var id: String { Self.key(name) }

    public static func key(_ name: String) -> String {
        name.folding(options: [.widthInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .filter { $0.isLetter || $0.isNumber }
    }

    static func valid(_ name: String) -> Bool {
        (2...40).contains(name.count) && key(name).count >= 2 &&
        !["项目","产品","软件","工具","应用","项目名称","产品名称","这个项目","当前项目","新项目","app","demo","mvp","工作区","未命名","这个产品"].contains(key(name)) &&
        name.range(of: #"^[\p{L}\p{N}][\p{L}\p{N} .+_-]*$"#, options: .regularExpression) != nil &&
        !unsafe(name)
    }

    static func unsafe(_ text: String) -> Bool {
        SessionCatalog.holdsSecret(text) || text.range(of: #"(?i)已隐去|账号|密码|密钥|口令|令牌|glpat-|token|https?://|\b\d{1,3}(?:\.\d{1,3}){3}\b|[\w.+-]+@[\w.-]+\.|\d{7,}|[a-zA-Z0-9_-]{28,}"#, options: .regularExpression) != nil
    }
}

public struct ProductDiscovery: Sendable {
    public private(set) var sessions = 0
    public private(set) var turns = 0
    public private(set) var messages = 0
    public private(set) var findings: [ProductFinding] = []

    public init() {}

    public func pending(in business: Business) -> [ProductFinding] {
        let known = Set((business.projectFiles ?? []).flatMap { $0.keys + [ProductFinding.key($0.name)] } +
            (business.initiatives ?? []).map { ProductFinding.key($0.title) } +
            (business.ignoredProjects ?? []))
        return findings.filter { !known.contains($0.id) }
    }

    public func evidence(for keys: [String]) -> [ProductSignal] {
        var seen = Set<String>()
        return findings.filter { keys.contains($0.id) }.flatMap(\.signals)
            .sorted { ($0.byFolder ? 0 : 1, $0.date ?? .distantPast) > ($1.byFolder ? 0 : 1, $1.date ?? .distantPast) }
            .filter { seen.insert($0.id).inserted }
    }

    // Explicit project naming works even in a general chat or in a parent repository.
    private static let patterns = [
            #"(?:项目名(?:称)?|产品名(?:称)?|项目叫做?|产品叫做?|立项|项目|产品)\s*[：:]\s*[「“《]?([\p{L}\d.+_-]{2,28})"#,
            #"(?:项目叫做?|产品叫做?|项目命名为|项目用来做|开发一款|开发一个|做一款|启动项目)\s*[「“《]?([\p{L}\d.+_-]{2,24}?)(?=\s*(?:项目|产品|[，。！、,」”》]|$| +))"#,
            #"(?:开发|实现|上线|立项|推进|打样|迭代|继续做|启动|制作|设计|重做)\s*[「“《]([^」”》\n]{2,24})[」”》]"#,
            #"([A-Za-z][A-Za-z0-9_-]{2,24})\s*(?:这个算一个项目|项目立项|产品立项|这个项目|(?:\s+v?\d+\.\d+\s*)?打样)"#,
            #"(?:^|[/\\])([A-Z][a-z]+[A-Z][A-Za-z0-9_-]{2,20})(?=[\p{Han}])"#,
            #"^([\p{L}\d.+_-]{2,24})\s*(?:这个算一个项目|算一个项目|单独立项|独立立项)"#
        ].compactMap { try? NSRegularExpression(pattern: $0) }
    // A single request may name several separately deployed products.
    private static let shortName = try! NSRegularExpression(
        pattern: #"(?:简称叫|简称为|简称[：:])[ \t]*[「“\x60]?([A-Za-z][A-Za-z0-9]*(?:(?:[ \t]*[-_][ \t]*|[ \t]+)[A-Za-z0-9]+){0,4})"#)
    private static func names(_ text: String) -> [String] {
        var result = [String]()
        for expression in patterns + [shortName] {
            for match in expression.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let found = Range(match.range(at: 1), in: text) else { continue }
                let name = String(text[found]).trimmingCharacters(in: .whitespaces)
                    .replacingOccurrences(of: #"[ \t]*([-_])[ \t]*"#, with: "$1", options: .regularExpression)
                if ProductFinding.valid(name) { result.append(name) }
            }
        }
        return result
    }

    /// Compare only the separators in a name. Never merge a longer ASCII word or sibling product.
    private static func mentions(_ text: String, normalized: String, key: String) -> Bool {
        guard key.count >= 3 || (key.count == 2 && key.contains(where: { !$0.isASCII })), normalized.contains(key) else { return false }
        let name = key.map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: #"[-_ \t]*"#)
        return text.range(of: #"(?<![a-z0-9])"# + name + #"(?![a-z0-9])"#, options: .regularExpression) != nil
    }

    public init(database: TeamDatabase, catalog: [CatalogEntry], events: [GroupEvent], business: Business, localNames: Set<String> = []) throws {
        sessions = catalog.count
        var names = [String: String]()
        func register(_ name: String) {
            let key = ProductFinding.key(name)
            if names[key] == nil && ProductFinding.valid(name) { names[key] = name }
        }

        for item in business.initiatives ?? [] { register(item.title) }
        for item in business.projectFiles ?? [] { register(item.name) }
        for product in business.products { register(product.name) }
        for entry in catalog { if let name = entry.filed { register(name) } }
        for name in localNames.sorted() { register(name) }
        let aliases = (business.projectFiles ?? []).flatMap(\.keys)
        var candidates: [(String, String?, [String], ProductSignal)] = []
        var hints = [String:String]()
        let localKeys = Set(localNames.map(ProductFinding.key))
        var hits = [String: [ProductSignal]]()
        let actions = [
            ("命名", ["简称叫", "简称为", "简称：", "简称:"]),
            ("立项", ["立项", "启动项目", "项目叫", "项目名", "产品名", "项目用来做", "算一个项目", "转为团队项目"]),
            ("打样", ["打样", "打印文件", "试制", "样机"]),
            ("交付", ["验收", "交付", "上架", "上线", "提交版本", "发版", "部署"]),
            ("开发", ["开发", "修复", "实现", "重构", "写代码", "代码架构", "迭代", "适配", "新增功能", "版本管理", "打包", "继续做", "做一款", "制作"]),
            ("验证", [ "回归测试", "实机测试", "测试用例", "试点", "用户访谈", "复测", "测试", "验证"]),
            ("设计", ["产品设计", "设计方案", "产品需求", "设计", "原型", "demo", "mvp"])
        ]
        func collect(_ input: String, _ entry: CatalogEntry?, _ key: String, _ date: Date?) {
            let raw = String(input.prefix(600)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !raw.hasPrefix("## Referenced"), !raw.hasPrefix("<"), !raw.hasPrefix("# "),
                  !raw.hasPrefix("你是 Myteam"), !raw.hasPrefix("你之前提出的问题") else { return }
            let text = (raw.components(separatedBy: "\n\n").first ?? raw).replacingOccurrences(of: "&#x20;", with: " ")
            let lower = text.lowercased()
            let extra = !localNames.isEmpty && ["优化", "评测", "训练", "核验", "数据处理", "做处理", "打包", "改版", "重做", "打印", "调试", "评估"].contains(where: lower.contains)
            let action = actions.first(where: { $0.1.contains(where: lower.contains) })?.0 ?? (extra ? "推进" : nil)
            let followUp = ["打不开", "软著", "版本更新", "更新版本", "操作手册", "整理代码"].contains(where: lower.contains)
            guard action != nil || followUp,
                  !["暂不","别做","不做","先不","不用做","暂停","停止","取消","放弃","只讨论","假设","举例","如果","可以做什么","这个项目叫啥","简历","竞品","调研一下","不立项","不要做","不要立项","是否","如何","能否","怎么","吗","?","？"].contains(where: text.contains),
                  !ProductFinding.unsafe(text) else { return }
            let explicit = Self.names(text)
            for name in explicit { register(name) }
            let signal = ProductSignal(session: entry?.id, key: key, tool: entry?.session.engine.rawValue ?? "Myteam",
                                       date: date, action: action ?? "维护", excerpt: String(text.prefix(160)))
            candidates.append((lower, entry?.filed, explicit, signal))
        }
        func classify(_ lower: String, _ filed: String?, _ explicit: [String], _ signal: ProductSignal) {
            let normalized = lower.replacingOccurrences(of: #"[-_ \t]+"#, with: "", options: .regularExpression)
            var keys = Set(explicit.map(ProductFinding.key))
            if keys.isEmpty || !localNames.isEmpty {
                keys.formUnion(names.keys.filter { Self.mentions(lower, normalized: normalized, key: $0) })
                keys.formUnion(aliases.filter { Self.mentions(lower, normalized: normalized, key: $0) })
            }
            // Replies may disambiguate a follow-up, but never create a name, version
            // or job. Only use a unique match against existing local evidence.
            if keys.isEmpty, let hint = hints[signal.id] {
                let normalizedHint = hint.replacingOccurrences(of: #"[-_ \t]+"#, with: "", options: .regularExpression)
                let matches = localKeys.filter { Self.mentions(hint, normalized: normalizedHint, key: $0) }
                let specific = matches.filter { k in !matches.contains { $0 != k && $0.contains(k) } }
                if specific.count == 1, let key = specific.first {
                    var inferred = signal
                    inferred.byReply = true
                    hits[key, default: []].append(inferred)
                    return
                }
            }
            if keys.isEmpty && ["命名", "维护"].contains(signal.action) { return }
            var signal = signal
            if keys.isEmpty, let filed, let name = names[ProductFinding.key(filed)] {
                signal.byFolder = true
                keys.insert(ProductFinding.key(name))
            }
            for id in keys { hits[id, default: []].append(signal) }
        }
        for entry in catalog {
            try Task.checkCancellation()
            let rows = try database.projectQuestions(entry.id, hints: !localNames.isEmpty)
            for row in rows {
                turns += 1
                let count = candidates.count
                collect(row.user, entry, row.key, row.date)
                if candidates.count > count, !row.reply.isEmpty, let signal = candidates.last?.3 {
                    let hint = String(row.reply.prefix(240)).lowercased()
                    if !ProductFinding.unsafe(hint) { hints[signal.id] = hint }
                }
            }
        }
        for turn in business.secretaryTurns ?? [] where !localNames.isEmpty {
            messages += 1
            collect(turn.message, nil, turn.id.uuidString, turn.created)
        }
        for event in events where event.automatic != true {
            if case .user(let text) = event.kind {
                messages += 1
                collect(text, nil, event.id.uuidString, event.sentAt)
            }
        }
        for (text, filed, explicit, signal) in candidates {
            try Task.checkCancellation()
            classify(text, filed, explicit, signal)
        }
        findings = hits.compactMap { key, list in
            guard let name = names[key] ?? (aliases.contains(key) ? key : nil), localKeys.contains(key) || aliases.contains(key) || list.contains(where: { ["命名","立项","打样","开发","交付"].contains($0.action) }) ||
                    list.count >= 2 && list.contains(where: { $0.action == "验证" || $0.action == "设计" }) else { return nil }
            return ProductFinding(name: name, signals: list.sorted { ($0.byFolder ? 0 : 1, $0.date ?? .distantPast) > ($1.byFolder ? 0 : 1, $1.date ?? .distantPast) })
        }.sorted { ($0.signals.first?.date ?? .distantPast, $0.name) > ($1.signals.first?.date ?? .distantPast, $1.name) }
    }
}

extension Business {
    @discardableResult public mutating func collectProject(_ name: String, summary: String, keys: [String]) throws -> UUID {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = ProductFinding.key(name)
        let note = summary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard ProductFinding.valid(name), note.count <= 800, !ProductFinding.unsafe(note) else {
            throw ClientError("请填写简短的产品名和不含敏感信息的说明。")
        }
        let linked = (initiatives ?? []).first { ProductFinding.key($0.title) == key }?.id
        var files = projectFiles ?? []
        let all = Set(keys + [key])
        guard !files.contains(where: { ProductFinding.key($0.name) != key && !all.isDisjoint(with: $0.keys) }) else {
            throw ClientError("这组对话已经归入其他项目。")
        }
        if let index = files.firstIndex(where: { ProductFinding.key($0.name) == key }) {
            files[index].initiative = linked ?? files[index].initiative
            files[index].keys = all.union(files[index].keys).sorted()
            if !note.isEmpty { files[index].summary = note }
            projectFiles = files
            return files[index].id
        }
        let file = ProductFile(id: UUID(), name: name, summary: note, keys: all.sorted(), initiative: linked)
        projectFiles = files + [file]
        return file.id
    }
}
