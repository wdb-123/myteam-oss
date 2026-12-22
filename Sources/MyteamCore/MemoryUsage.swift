import Foundation

/// The helper only appends one event byte per call in the CLI's private
/// temporary directory. Never persist a query, returned text or session ID.
package struct MemoryUsage: Codable, Equatable, Sendable {
    package static let variable = "MYTEAM_LOOKUP_METER"
    package var characters = 0
    package var suggested: Bool?
    package var searches = 0
    package var hits = 0
    package var pages = 0
    package var errors = 0

    package init() {}

    static func record(_ event: UInt8) {
        guard let path = ProcessInfo.processInfo.environment[variable] else { return }
        let file = URL(fileURLWithPath: path), directory = file.deletingLastPathComponent()
        guard file.lastPathComponent == "lookups", directory.lastPathComponent.hasPrefix("myteam-"),
              UUID(uuidString: String(directory.lastPathComponent.dropFirst(7))) != nil,
              directory.deletingLastPathComponent().resolvingSymlinksInPath().path == FileManager.default.temporaryDirectory.resolvingSymlinksInPath().path else { return }
        let fd = open(path, O_WRONLY | O_APPEND | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size < 65536 else { return }
        var byte = event
        _ = write(fd, &byte, 1)
    }

    mutating func collect(_ url: URL) {
        guard let reader = try? FileHandle(forReadingFrom: url) else { return }
        defer { try? reader.close() }
        for byte in (try? reader.read(upToCount: 65536)) ?? Data() {
            switch byte {
            case 1: searches += 1; hits += 1
            case 2: searches += 1
            case 3: pages += 1
            case 4: errors += 1
            default: break
            }
        }
    }
}

package struct MemoryRun: Codable, Equatable, Sendable {
    let id: UUID
    package let employee: String
    package let duty: String
    package let project: UUID?
    let at: Date
    let usage: MemoryUsage
    let tokens: TokenUsage?
}

extension Business {
    package mutating func trackMemory(_ run: Run, usage: MemoryUsage, tokens: TokenUsage?, project: UUID? = nil) {
        guard memoryRuns?.contains(where: { $0.id == run.id }) != true else { return }
        let role = run.assignment.role
        if memoryRuns == nil { memoryRuns = [] }
        memoryRuns?.append(MemoryRun(id: run.id, employee: role.id, duty: role.duty, project: project,
                                     at: Date(), usage: usage, tokens: tokens))
        if let count = memoryRuns?.count, count > 1000 { memoryRuns?.removeFirst(count - 1000) }
    }

    package func memoryReport(members: [Role], duty: String = "", project: UUID? = nil, now: Date = Date()) -> [String] {
        let cutoff = now.addingTimeInterval(-28 * 86400)
        let rows = (memoryRuns ?? []).filter {
            $0.at >= cutoff && (project == nil || $0.project == project) && (duty.isEmpty || $0.duty == duty)
        }
        let grouped = Dictionary(grouping: rows, by: \.employee)
        return grouped.keys.sorted().map { id in
            let entries = grouped[id] ?? []
            let person = members.first { $0.id == id }?.title ?? (entries.first?.duty ?? "") + "（历史员工）"
            let metrics = entries.map(\.usage)
            let suggestions = metrics.compactMap(\.suggested)
            let searches = metrics.reduce(0) { $0 + $1.searches }
            let hits = metrics.reduce(0) { $0 + $1.hits }
            let pages = metrics.reduce(0) { $0 + $1.pages }
            let errors = metrics.reduce(0) { $0 + $1.errors }
            let chars = metrics.reduce(0) { $0 + $1.characters }
            let known = entries.compactMap(\.tokens)
            let total = known.reduce(0) { $0 + $1.total }
            let tokens = known.isEmpty ? "用量未知" : "\(known.count) 次可计量，共 \(total) token，平均 \(total / known.count) / 次"
            let automatic = suggestions.isEmpty ? "无自动检索" : "自动命中 \(suggestions.filter { $0 }.count)/\(suggestions.count)"
            let manual = searches == 0 ? "无主动搜索" : "主动搜索命中 \(hits)/\(searches)"
            return "\(person) · \(entries.count) 次任务 · \(tokens)\n背景 \(chars) 字 · \(automatic) · \(manual) · 原文 \(pages) 页 · 错误 \(errors) 次"
        }
    }
}
