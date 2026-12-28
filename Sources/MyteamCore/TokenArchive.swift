import Foundation

/// One launched CLI invocation. A message can have several receipts, including
/// attempts on another engine. Never persist prompts, tool arguments or replies here.
package struct TokenReceipt: Codable, Sendable, Identifiable, Equatable {
    package let id: UUID
    package let message: UUID
    package let employee: String
    package let name: String
    package let duty: String
    package let engine: Engine
    package let model: String?
    package let activity: String
    package let date: Date
    package let usage: TokenUsage?
    package let failed: Bool

    package init(id: UUID = UUID(), message: UUID, role: Role, engine: Engine, model: String?, activity: String,
                 date: Date = Date(), usage: TokenUsage?, failed: Bool) {
        self.id = id
        self.message = message
        employee = role.id
        name = role.title
        duty = role.duty
        self.engine = engine
        self.model = model.map { String($0.prefix(100)) }
        self.activity = activity
        self.date = date
        self.usage = usage
        self.failed = failed
    }

    init(columns r: [String?]) throws {
        guard let key = r[0].flatMap(UUID.init(uuidString:)), let task = r[1].flatMap(UUID.init(uuidString:)),
              let employee = r[2], let name = r[3], let duty = r[4], let engine = r[5].flatMap(Engine.init(rawValue:)),
              let activity = r[7], let seconds = r[8].flatMap(Double.init) else { throw CocoaError(.fileReadCorruptFile) }
        id = key
        message = task
        self.employee = employee
        self.name = name
        self.duty = duty
        self.engine = engine
        model = r[6]
        self.activity = activity
        date = Date(timeIntervalSince1970: seconds)
        failed = r[12] == "1"
        if let input = r[9].flatMap(Int.init), let output = r[11].flatMap(Int.init) {
            guard let measured = TokenUsage(input: input, cached: r[10].flatMap(Int.init), output: output) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            usage = measured
        } else { usage = nil }
    }

    package static func taskTitle(_ text: String) -> String {
        String(SessionCatalog.clean(text).prefix(120))
    }

    package var tool: String { engine.displayName + (model.map { " · " + $0 } ?? "") }
    package var detail: String {
        tool + (failed ? " · 未完成" : "") + " · " + (usage.map { $0.detail + " Token" } ?? "用量未知")
    }
}

package struct TokenSummary: Sendable {
    package let count, unknown, input, output: Int
    package let cached: Int?
    package var total: Int { input + output }
    package var label: String {
        guard count > unknown else { return "Token 用量未知" }
        let cache = cached.map { "（缓存读取 \($0.formatted())）" } ?? "（缓存未知）"
        let partial = unknown > 0 ? "已知 " : ""
        let gap = unknown > 0 ? " · \(unknown) 次未知" : ""
        return "\(partial)\(total.formatted()) Token · 输入 \(input.formatted())\(cache) · 输出 \(output.formatted())" + gap
    }

    package init(_ rows: [TokenReceipt]) {
        let measured = rows.compactMap(\.usage)
        count = rows.count
        unknown = count - measured.count
        input = measured.reduce(0) { $0 + $1.input }
        output = measured.reduce(0) { $0 + $1.output }
        cached = measured.allSatisfy { $0.cached != nil } ? measured.compactMap(\.cached).reduce(0,+) : nil
    }
}

package struct TokenArchive: Codable, Sendable {
    package private(set) var rows = [TokenReceipt]()
    private var byMessage = [UUID: [Int]]()
    private var seen = Set<UUID>()

    package init() {}
    package init(from decoder: Decoder) throws {
        for item in try decoder.singleValueContainer().decode([TokenReceipt].self) { append(item) }
    }
    package func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rows)
    }
    package mutating func append(_ receipt: TokenReceipt) {
        guard seen.insert(receipt.id).inserted else { return }
        byMessage[receipt.message, default: []].append(rows.count)
        rows.append(receipt)
    }
    package func receipts(_ id: UUID) -> [TokenReceipt] {
        (byMessage[id] ?? []).map { rows[$0] }
    }

    package func recent(days: Int, now: Date = Date()) -> [TokenReceipt] {
        guard days > 0 else { return rows }
        let calendar = Calendar.current
        let start = calendar.date(byAdding: .day, value: 1 - days, to: calendar.startOfDay(for: now)) ?? now
        return rows.filter { $0.date >= start && $0.date <= now }
    }

    // HR receives counts only, with no question, reply, private task title or session ID.
    package func report(days: Int, now: Date = Date()) -> [String] {
        let groups = Dictionary(grouping: recent(days: days, now: now), by: \.employee)
        var ranked: [(Int, String)] = []
        for calls in groups.values {
            guard let name = calls.last?.name else { continue }
            let sum = TokenSummary(calls)
            let tools = Dictionary(grouping: calls, by: \.tool).map { tool, items in
                "\(tool) \(items.count) 次，\(TokenSummary(items).label)"
            }.sorted().joined(separator: "；")
            let peak = calls.compactMap { $0.usage?.total }.max().map { "，单次最高 \($0)" } ?? ""
            let failures = calls.filter { $0.failed }.count
            let title = "\(name) · \(calls.count) 次调用，\(failures) 次未完成，\(sum.label)"
            ranked.append((sum.total, title + peak + "\n" + tools))
        }
        return ranked.sorted { a,b in a.0 == b.0 ? a.1 < b.1 : a.0 > b.0 }.map { $0.1 }
    }
}

/// Inherited by parallel steps inside a task. Independently dispatched employees
/// install their own scope, so a subordinate never bills its parent a second time.
package struct TokenCapture: Sendable {
    @TaskLocal package static var current: TokenCapture?
    package let record: @MainActor @Sendable (Engine, String?, TokenUsage?, Bool) -> Void
    package init(record: @escaping @MainActor @Sendable (Engine, String?, TokenUsage?, Bool) -> Void) {
        self.record = record
    }
}
