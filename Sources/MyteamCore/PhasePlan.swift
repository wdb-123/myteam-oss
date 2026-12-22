import Foundation

/// A recommendation is data only. The source report and roster are rechecked on approval.
public struct PhasePlan: Codable, Equatable, Sendable {
    public struct Job: Codable, Equatable, Sendable {
        public let priority: String
        public let person: String
        public let task: String
        public let member: String
        public let writes: Bool
    }
    public let source: UUID
    public let project: UUID
    public let reviewer: String
    public let reviewerName: String
    public let directory: String
    public var jobs: [Job]
    public var hasUpdate: Bool
    public var urgent: [Job] { jobs.filter { $0.priority == "P0" } }
    public var recommendation: String {
        let next = urgent.isEmpty ? jobs : urgent
        guard !urgent.isEmpty else { return "这 \(jobs.count) 项均为后续建议。建议先收尾，条件具备后再安排。" }
        return "有 \(next.count) 项 P0 建议，请先核对已有成果，只补缺口。" +
            (next.count == jobs.count ? "" : "通过验收后再安排其余 \(jobs.count - next.count) 项。")
    }

    static func rows(_ report: String) -> [[String]]? {
        func cells(_ line: String) -> [String] {
            guard line.hasPrefix("|"), line.hasSuffix("|") else { return [] }
            return line.dropFirst().dropLast().split(separator: "|", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "*")) }
        }
        let lines = report.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        var heading = false, fenced = false
        for (i, line) in lines.enumerated() {
            if line.hasPrefix("```") || line.hasPrefix("~~~") { fenced.toggle(); continue }
            if fenced || line.isEmpty { continue }
            if line.hasPrefix("#") { heading = line.contains("下一阶段") || line.contains("下一轮"); continue }
            guard heading, cells(line) == ["优先级","负责人","任务"], i+2 < lines.count else { continue }
            let rule = cells(lines[i+1])
            guard rule.count == 3, rule.allSatisfy({ $0.contains("-") && $0.allSatisfy { "-:".contains($0) } }) else { return nil }
            var result = [[String]]()
            for row in lines.dropFirst(i+2).prefix(while: { $0.hasPrefix("|") }) {
                let values = cells(row)
                guard values.count == 3, ["P0","P1","P2"].contains(values[0]),
                      !values[1].isEmpty, (1...500).contains(values[2].count), !result.contains(values) else { return nil }
                result.append(values)
            }
            return result.isEmpty ? nil : result
        }
        return nil
    }
}

public extension Workspace {
    func nextPhase(for item: Initiative) -> PhasePlan? {
        guard item.canRepeat, item.canComplete, let grant = item.trial, let owner = item.ownerID,
              let reviewer = active.first(where: { $0.id == owner && $0.duty == "产品" }),
              roles[reviewer]?.directory == grant.workspace else { return nil }
        if let rest = item.remainingPhase { return rest }
        guard let last = item.step(.acceptance).run,
              let cutoff = runs.last(where: { $0.id == last })?.finished,
              let start = events.lastIndex(where: { $0.run == last }) else { return nil }
        var updated = false
        for event in events[start...].reversed() {
            guard let run = event.run, case .report(let author, let message, let file) = event.kind,
                  author.id == owner, let record = runs.last(where: { $0.id == run }),
                  record.outcome == .completed, record.employeeID == owner,
                  record.directory == grant.workspace, record.finished >= cutoff else { continue }
            let report = file?.fullReply(for: message) ?? message
            let path = String(grant.directory.dropFirst(grant.workspace.count + 1))
            guard run == last || report.contains(path + "/") || report.contains(item.title) else { continue }
            guard let rows = PhasePlan.rows(report) else { updated = true; continue }
            guard item.dismissedPhase != run, item.phase?.source != run else { return nil }
            var jobs: [PhasePlan.Job] = []
            for row in rows {
                let matches = active.filter { $0.shortName == row[1] || $0.title == row[1] }
                guard matches.count == 1, let role = matches.first, roles[role]?.directory == grant.workspace else { return nil }
                let writes = roles[role]?.engine == .codex &&
                    (role.id == grant.lead || projectMember(for: .operations, in: item) == role)
                jobs.append(.init(priority: row[0], person: role.title, task: row[2], member: role.id, writes: writes))
            }
            return PhasePlan(source: run, project: item.id, reviewer: owner, reviewerName: reviewer.title,
                             directory: grant.directory, jobs: jobs, hasUpdate: updated)
        }
        return nil
    }

    func approvedPhase(_ plan: PhasePlan, in item: Initiative, urgentOnly: Bool) throws -> Initiative {
        guard plan == nextPhase(for: item), let old = item.trial, !plan.jobs.isEmpty else {
            throw ClientError("分工或项目状态已变化，请重新核对。")
        }
        let selected = urgentOnly ? plan.urgent : plan.jobs
        guard !selected.isEmpty, selected.allSatisfy({ job in
            active.contains { role in
                role.id == job.member && job.person == role.title && roles[role]?.directory == old.workspace &&
                (!job.writes || (roles[role]?.engine == .codex &&
                    (role.id == old.lead || projectMember(for: .operations, in: item) == role)))
            }
        }) else { throw ClientError("员工或目录权限已变化，请核对后再派发。") }
        let grant = try ProjectTrial(directory: old.directory, workspace: old.workspace, lead: old.lead,
            writers: Set(selected.filter(\.writes).map(\.member)), objective: "仅执行本轮明确派发的任务。已有成果先复核，避免重复开发。")
        var next = item
        next.archiveExecution()
        next.trial = grant
        next.phase = plan
        next.phase?.jobs = selected
        let remaining = plan.jobs.filter { !selected.contains($0) }
        next.remainingPhase = remaining.isEmpty ? nil : plan
        next.remainingPhase?.jobs = remaining
        next.steps += selected.indices.map { Initiative.Step(work: .package($0)) }
        next.steps.append(.init(work: .acceptance))
        return next
    }
}

public extension Initiative {
    func job(_ work: Work) -> PhasePlan.Job? {
        guard case .package(let i) = work, let jobs = phase?.jobs, jobs.indices.contains(i) else { return nil }
        return jobs[i]
    }
    mutating func dismissPhase(_ source: UUID) {
        dismissedPhase = source
        remainingPhase = nil
    }
    internal mutating func archiveExecution() {
        evidence = nil
        let works = execution
        let completed = steps.filter { works.contains($0.work) }.map { step in
            var entry = step
            if let job = job(step.work) { entry.archivedTitle = job.priority + " · " + job.person + " · " + job.task }
            return entry
        }
        previousRounds = (previousRounds ?? []) + [completed]
        steps.removeAll { works.contains($0.work) }
        correction = nil
        correctionReview = nil
    }
}
