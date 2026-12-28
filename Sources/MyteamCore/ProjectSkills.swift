import Foundation

/// Decisions about skills use the roster and dispatch records, never an employee's generated answer.
public struct ProjectSkillPlan: Identifiable, Sendable {
    public let id: Initiative.Work
    public let member: Role?
    public let methods: [Capability]
    public let recorded: SkillRun?
    public var duty: String { member?.duty ?? id.duty }
    public var label: String {
        if let recorded { return recorded.label }
        guard member != nil else { return "缺少负责人" }
        return methods.isEmpty ? "缺少适用技能" : methods.map(\.versionLabel).joined(separator: " + ")
    }
}

public extension Capability {
    var versionLabel: String { name + (version.map { " v\($0)" } ?? "（内置）") }
}

public extension Workspace {
    func skillManager(watch: Routine?) -> Role? {
        let hr = active.filter { $0.duty == "HR" && roles[$0]?.directory != nil }
        return hr.first { $0.id == watch?.member } ?? (hr.count == 1 ? hr.first : nil)
    }

    func skillCheckRequest(_ duty: String, work: Initiative.Work? = nil) -> String {
        let sources = capabilities.first { $0.id == "skill-review" }?.guide.split(separator: "\n").compactMap(SkillReview.Source.init) ?? []
        if let work, let source = sources.first(where: { $0.duty == duty && $0.key == work.reviewSource }) {
            return "评测技能，优先\(duty)岗位的\(source.topic)。仅用内置摘要和虚构案例。"
        }
        if sources.contains(where: { $0.duty == duty }) {
            return "评测技能，优先\(duty)岗位。仅用内置摘要和虚构案例。"
        }
        return "给\(duty)岗位加一个能力。为项目交付起草可复用的核验方法，列出适用范围、普通和异常验证步骤，等待审批。只用虚构案例，不访问项目资料。"
    }

    /// No collection connectors or HR control flows in project prompts. The project
    /// remains the sole source of search permission and the trial limits still apply.
    internal func projectMethods(_ task: Assignment, work: Initiative.Work, canWrite: Bool) -> [Capability] {
        let role = task.role
        let eligible = capabilities.filter {
            $0.duty == role.duty && $0.stage == .ready && $0.connector == nil &&
            !CapabilityShelf.fixed.contains($0.id) && !$0.effects.contains(where: \.external) &&
            (canWrite || !$0.effects.contains(.code))
        }
        let primary: String?
        switch work {
        case .research: primary = "product-discovery"
        case .plan, .proposal, .acceptance: primary = "product-handoff"
        case .market: primary = "market-validation"
        case .sales: primary = "sales-pricing"
        case .leads: primary = "lead-analysis"
        case .content: primary = "content-draft"
        case .cost, .actualCost: primary = "project-costing"
        case .supply, .purchaseCheck: primary = "quote-compare"
        case .tech, .build, .operations, .package:
            switch role.duty {
            case "平台运维": primary = "ops-handoff"
            case "数据工程": primary = "data-check"
            case "算法研究": primary = "algorithm-check"
            case "机械设计": primary = "blender-modeling"
            case "研发": primary = role.title.contains("测试") ? "regression-check" : "engineering-delivery"
            case "市场": primary = "market-validation"
            case "销售": primary = "lead-analysis"
            case "财务": primary = "project-costing"
            case "采购": primary = "quote-compare"
            case "产品": primary = "product-handoff"
            case "HR": primary = "hr-matrix"
            default: primary = nil
            }
        }
        var result = eligible.filter { $0.id == primary }
        // The project title can contain another job's trigger words.
        let text = task.instruction.replacing(/^项目「[^\n]*?」·\s/, with: "")
        let matching = eligible.filter {
            guard $0.id != primary else { return false }
            if let source = work.reviewSource, $0.version != nil, $0.purpose.contains("（参考 \(source) · ") {
                return true
            }
            return $0.wanted(in: text)
        }
        if let extra = matching.first(where: { $0.version != nil }) ?? matching.first { result.append(extra) }
        return result
    }

    func projectPlan(_ item: Initiative, history: [SkillRun]) -> [ProjectSkillPlan] {
        let records = history.filter { $0.projectID == item.id }
        return item.steps.map { step in
            let member: Role?
            if let id = step.member, step.status != .waiting {
                member = active.first { $0.id == id && roles[$0]?.directory != nil }
            } else {
                member = projectMember(for: step.work, in: item)
            }
            let methods: [Capability] = member.map { role in
                let write = item.trial.map { $0.writers.contains(role.id) && roles[role]?.engine == .codex }
                    ?? (roles[role]?.access == .workspaceWrite)
                let writable: Bool
                switch step.work {
                case .build, .operations: writable = write
                case .package: writable = write && item.trial != nil
                default: writable = false
                }
                return capabilities(for: Assignment(role: role, instruction: item.instruction(for: step.work)),
                                    projectWork: step.work, canWrite: writable)
            } ?? []
            return ProjectSkillPlan(id: step.work, member: member, methods: methods,
                                    recorded: records.last { $0.id == step.run })
        }
    }

    func projectParent(of run: Run, in projects: [Initiative]) -> Initiative? {
        guard let lead = lead(of: run.assignment.role),
              let event = events.last(where: { $0.runs?.contains(run.id) == true }),
              event.by == lead.id, let parent = event.parent else { return nil }
        return projects.first { $0.steps.contains { $0.work == .build && $0.member == lead.id && $0.run == parent } }
    }

    /// Give HR only the job names. No project material goes to the skill benchmark.
    func projectReviewDuties(_ projects: [Initiative], history: [SkillRun]) -> [String] {
        var gaps = [String](), upcoming = [String]()
        for item in projects where item.stage == .preparing || item.stage == .running {
            let plans = projectPlan(item, history: history)
            let ready = item.ready()
            for (step, plan) in zip(item.steps, plans) where plan.member != nil {
                if step.status == .failed || (plan.methods.isEmpty && step.status != .done) {
                    gaps.append(plan.duty)
                } else if step.status == .running || ready.contains(step.work) {
                    upcoming.append(plan.duty)
                }
            }
        }
        return gaps + upcoming
    }
}

public extension Initiative.Work {
    /// An approved HR method for this topic can accompany a project step
    /// even when the generated task does not contain its chat trigger words.
    internal var reviewSource: String? {
        switch self {
        case .research: "interview-script"
        case .plan, .proposal, .acceptance: "pre-mortem"
        case .tech: "testing-strategy"
        case .build: "verification-before-completion"
        case .supply, .purchaseCheck: "vendor-review"
        case .market: "cro"
        case .content: "ab-testing"
        case .sales, .leads: "call-prep"
        case .cost, .actualCost: "xlsx"
        case .operations: "incident-response"
        case .package: nil
        }
    }

    /// Adapted conceptually from pm-skills/pre-mortem. Preserve all required output formats.
    var riskCheck: String {
        if self == .acceptance {
            return "核对各岗提出的失败风险及验证依据。只将影响本轮验收的未解决项列为阻塞，其他风险标明观察条件，不自动追加任务。保留约定的验收末行。"
        }
        return "假设本轮交付失败，只在确有风险时指出本岗最关键的一项，区分事实与假设，说明谁在何时用什么证据排除阻塞。融入原交付，不增加派单，不改变规定格式。"
    }
}
