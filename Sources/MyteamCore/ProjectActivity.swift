import Foundation

/// A local version is a claim about files on disk, never a release or a deployment.
public struct ProjectVersion: Sendable, Equatable {
    public let label: String
    public let source: URL
    private let parts: [Int]
    public var isDocument: Bool { ["md", "pdf", "docx"].contains(source.pathExtension.lowercased()) }

    init?(_ text: String, at source: URL) {
        guard let match = text.firstMatch(of: /(?i)(?:^|[-_ .])((?:v[0-9]{1,3}|[0-9]{1,3}\.[0-9]{1,4})(?:\.[0-9]{1,4}){0,3})(?:$|[ _-](?!alpha|beta|rc|preview))/) else { return nil }
        label = String(match.1)
        parts = label.lowercased().drop(while: { $0 == "v" }).split(separator: ".").compactMap { Int($0) }
        self.source = source
    }

    func newer(than other: Self?) -> Bool {
        guard let other else { return true }
        return other.parts.lexicographicallyPrecedes(parts)
    }
}

extension LocalProject {
    public var activityLabel: String {
        if active { return "近期在做" }
        if !signals.isEmpty { return "有相关对话" }
        return "仅本地资料"
    }

    // Keep independent copies separate, even when their normalised names coincide.
    var clues: [String] {
        var words = [name] + aliases
        let leaf = directory.lastPathComponent
        if let first = leaf.split(separator: "_").first, first.count >= 4,
           first.contains(where: \.isUppercase), first.contains(where: \.isLowercase),
           !first.contains(where: \.isNumber) { words.append(String(first)) }
        let ignored: Set<String> = ["python","readme","release","desktop","documents","downloads","scripts","developer","test","tests","demo","data","docs","src","build","client","server","sdk","api","tools","工作台","项目资料","下载","打印件","说明","设计说明","使用说明"]
        return Array(Set(words.filter { ProductFinding.valid($0) && !ignored.contains(ProductFinding.key($0)) &&
            $0.firstMatch(of: /(?i)^(?:[0-9]+(?:fps|hz)?|v[0-9.]+)$/) == nil }))
    }

    mutating func reconcile(_ evidence: [ProductSignal], since: Date, now: Date) {
        signals = Array(evidence.prefix(12))
        let recent = evidence.contains { signal in
            guard let date = signal.date, date >= since, date <= now else { return false }
            return !signal.byFolder || signal.session.map(sessionIDs.contains) == true
        }
        let copy = id.range(of: #"(?i)/(参考代码|开源代码|历史版本|备份|backup|[^/]+-build-[0-9]+)(/|$)"#, options: .regularExpression) != nil
        active = !copy && recent && modified.map { $0 >= since && $0 <= now } == true
    }
}

extension LocalProjectIndex {
    /// Use one registration and classification pass for all tools, staff chat and secretary.
    public mutating func crossCheck(database: TeamDatabase, catalog: [CatalogEntry], events: [GroupEvent],
                                    business: Business, now: Date = Date()) throws {
        let clues = Set(items.flatMap(\.clues))
        let scan = try ProductDiscovery(database: database, catalog: catalog, events: events,
                                        business: business, localNames: clues)
        let since = now.addingTimeInterval(-30 * 86400)
        let byKey = Dictionary(uniqueKeysWithValues: scan.findings.map { ($0.id, $0.signals) })
        var updated = items
        for i in updated.indices {
            try Task.checkCancellation()
            let keys = Set(updated[i].clues.map(ProductFinding.key))
            var seen = Set<String>()
            let signals = keys.flatMap { byKey[$0] ?? [] }
                .filter { seen.insert($0.id).inserted }
                .sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
            updated[i].reconcile(signals, since: since, now: now)
        }
        finishCheck(updated, scan: scan)
    }
}
