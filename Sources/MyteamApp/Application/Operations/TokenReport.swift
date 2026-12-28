import Foundation
import MyteamCore

extension AppStore {
    struct TokenMember: Identifiable {
        let id: String
        let name: String
        let calls: [TokenReceipt]
        let sum: TokenSummary
    }

    func tokenMembers(_ rows: [TokenReceipt]) -> [TokenMember] {
        let grouped = Dictionary(grouping: rows, by: \.employee)
        let roster = workspace.active + [workspace.secretary]
        var names = Dictionary(roster.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        for (id, calls) in grouped where names[id] == nil { names[id] = calls.last?.name }
        return names.map { id, name in
            let calls = grouped[id] ?? []
            return TokenMember(id: id, name: name, calls: calls, sum: TokenSummary(calls))
        }.sorted { a, b in
            if a.sum.total != b.sum.total { return a.sum.total > b.sum.total }
            return a.name < b.name
        }
    }

    /// n selects the period. Page using stable receipt/member IDs within each ranking.
    func phoneTokenUsage(_ request: RemotePacket) -> RemotePacket {
        let error = RemotePacket("documentError", id: request.id, text: "用量表已变化，请刷新。")
        guard live, !locked, let days = request.n, [1, 7, 30, 0].contains(days) else { return error }
        let calls = tokenBook.recent(days: days)
        func row(_ id: String, _ name: String, _ sum: TokenSummary, receipt: TokenReceipt? = nil) -> RemotePacket.UsageRow {
            let known = sum.count > sum.unknown
            return .init(id: id, name: String(name.prefix(120)), count: sum.count, unknown: sum.unknown,
                         input: known ? sum.input : nil, cached: known ? sum.cached : nil,
                         output: known ? sum.output : nil, date: receipt?.date, failed: receipt?.failed ?? false)
        }
        func page<T>(_ list: [T], key: (T) -> String, render: (T) -> RemotePacket.UsageRow) -> RemotePacket? {
            var start = 0
            if let cursor = request.before {
                guard let index = list.firstIndex(where: { key($0) == cursor }) else { return nil }
                start = index + 1
            }
            var packet = RemotePacket("tokenUsage", id: request.id, member: request.member)
            packet.usageRows = list.dropFirst(start).prefix(32).map(render)
            packet.more = list.count > start + 32
            return packet
        }
        if let employee = request.member {
            let list = calls.filter { $0.employee == employee }.sorted {
                let a = $0.usage?.total ?? -1, b = $1.usage?.total ?? -1
                return a != b ? a > b : $0.date > $1.date
            }
            guard var reply = page(list, key: { $0.id.uuidString }, render: {
                row($0.id.uuidString, $0.tool, TokenSummary([$0]), receipt: $0)
            }) else { return error }
            reply.usageTotal = row(employee, list.last?.name ?? "员工", TokenSummary(list))
            return reply
        }
        guard var reply = page(tokenMembers(calls), key: { $0.id }, render: { row($0.id, $0.name, $0.sum) }) else { return error }
        reply.usageTotal = row("team", "全员", TokenSummary(calls))
        return reply
    }
}
