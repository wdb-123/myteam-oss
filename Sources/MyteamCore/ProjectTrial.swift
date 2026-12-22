import Foundation

/// An explicit, one-round grant. Never derived from model output or project notes.
public struct ProjectTrial: Codable, Equatable, Sendable {
    public let directory: String
    public let workspace: String
    public let lead: String
    public let writers: Set<String>
    public let started: Date
    public let objective: String

    public init(directory: String, workspace: String, lead: String, writers: Set<String>, objective: String) throws {
        self.directory = directory
        self.workspace = workspace
        self.lead = lead
        self.writers = writers
        self.objective = objective.trimmingCharacters(in: .whitespacesAndNewlines)
        started = Date()
        guard self.objective.count <= 2000 else { throw ClientError("本轮要求请控制在 2000 字以内。") }
        try validate()
    }

    public func validate() throws {
        let url = URL(fileURLWithPath: directory)
        guard EmployeeAccess.canGrant(in: workspace), EmployeeAccess.canGrant(in: directory),
              directory.hasPrefix(workspace + "/"), url.standardizedFileURL.path == directory,
              !directory.dropFirst(workspace.count).split(separator: "/").contains(where: { $0.hasPrefix(".") }) else {
            throw ClientError("请选择研发工作区内独立的项目子目录，不能使用隐藏目录或符号链接。")
        }
    }

    public var instructions: String {
        """
        本轮仅开展内部离线试点。唯一交付目录为 \(directory)，以本轮目录为准。只使用合成数据，保留已有文件、既有批次和他人改动。禁止外联、联网查资料、客户数据、凭证、花费、提交、发布和生产操作。不要为这些操作申请批准。缺少市场或成本数据直接标明未知。
        本轮要求：\(objective)
        """
    }

    public func access(member: String, engine: Engine, workspace path: String, work: Initiative.Work, delegated: Bool) throws -> EmployeeAccess {
        try validate()
        guard workspace == path else { throw ClientError("成员工作区已变化，请核对本轮目录。") }
        guard engine == .codex, writers.contains(member) else { return .readOnly }
        switch work {
        case .build where delegated || member == lead: return .workspaceWrite
        case .operations where !delegated, .package where !delegated: return .workspaceWrite
        default: return .readOnly
        }
    }
}

public extension Initiative {
    var canRepeat: Bool {
        stage == .running && approved != nil && execution.contains(.acceptance)
        && step(.acceptance).status == .done && !steps.contains { [.running, .asking, .failed].contains($0.status) }
    }

    mutating func startTrial(_ grant: ProjectTrial) {
        guard (stage == .deciding && strategy.allowsBuild) || (canRepeat && (trial == nil || canComplete)) else { return }
        if canRepeat {
            archiveExecution()
            phase = nil
            remainingPhase = nil
            for work in [Work.build, .content, .leads, .operations, .acceptance] { steps.append(Step(work: work)) }
        } else { approve() }
        correction = nil
        correctionReview = nil
        trial = grant
        for work in [Work.purchaseCheck, .actualCost] where !steps.contains(where: { $0.work == work }) {
            steps.append(Step(work: work))
        }
    }
}

public extension Workspace {
    func trial(for item: Initiative, directory: String, objective: String) throws -> ProjectTrial {
        guard let lead = projectMember(for: .build, in: item), let root = roles[lead]?.directory,
              roles[lead]?.engine == .codex else {
            throw ClientError("目录内协作读写需要使用 Codex 的研发负责人。其他工具仍可使用原有员工授权。")
        }
        let members = [lead] + hands(of: lead) + [projectMember(for: .operations, in: item)].compactMap { $0 }
        let writers = members.filter { roles[$0]?.directory == root && roles[$0]?.engine == .codex }
        return try ProjectTrial(directory: directory, workspace: root, lead: lead.id, writers: Set(writers.map(\.id)), objective: objective)
    }
}

public extension ProjectTrial {
    /// No button selection, question classification or implied escalation. The employee may
    /// finish within scope, or explicitly return an unresolved decision on the second pass.
    static func needsReview(_ text: String) -> Bool {
        MemoryNotes.split(text).ask != nil
    }

    static let resolve = """
    先核对上面的本轮授权、目录和已有决策，不执行新增操作，不代用户同意。仅在原范围内完成可做的事。资料不足写待验证，超范围的联网、扩权、支出和外联不要执行。例行交付和已明确事项直接回报。若确有无法绕开的新决定，保留 myteam-ask 让用户处理。
    """

    static let verdict = """
    按本轮证据核对实际文件、运行输出、异常及未验证项。若核心功能或交付物有可修复的明确缺陷，在最后一行单独给出「【返工】工作编号 具体缺陷和验收条件」，一次只退一岗。编号仅限 build、content、leads、operations、purchaseCheck、actualCost。否则在最后一行单独写「【验收】通过」或「【验收】待核验」。真实客户、付费和生产验证在本轮范围外，不作为离线验收阻塞项。不要追加其他代码块。
    """
}

public extension Initiative {
    struct ReleaseRecord: Codable, Equatable, Sendable {
        public let review: UUID
        public let version: String
        public let target: String
        public let rollback: String
        public let receipt: String
        public let recorded: Date
    }

    var reviewID: UUID? { steps.first { $0.work == .acceptance && $0.status == .done }?.run }
    var needsCloseout: Bool { trial != nil && canRepeat && reviewID != nil }
    var reviewStatus: String {
        if release != nil { return "已登记上线" }
        if stage == .release || stage == .parked { return stage.rawValue }
        if stage == .done { return "离线项目已完成" }
        return canComplete ? "离线验收通过" : "待补证 · 已暂停派单"
    }

    /// End a round without changing its verdict. Keep deferred work and the original report.
    mutating func parkRound(_ review: UUID) {
        guard needsCloseout, reviewID == review else { return }
        stage = .parked
    }

    mutating func resumeReview(_ review: UUID) {
        guard [.parked, .release].contains(stage), reviewID == review else { return }
        stage = .running
    }

    /// Only the owner reviews new evidence. Never replay the contributors or inherit write access.
    @discardableResult mutating func requestReview(_ note: String) -> Bool {
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard needsCloseout, !canComplete, (1...2000).contains(text.count), text != evidence,
              let index = steps.firstIndex(where: { $0.work == .acceptance }),
              steps[index].member == ownerID, ownerID != nil else { return false }
        priorReviews = (priorReviews ?? []) + [steps[index]]
        steps[index] = Step(work: .acceptance)
        evidence = text
        return true
    }

    mutating func enterReleaseReview(_ review: UUID) {
        guard needsCloseout, materialsApproved, reviewID == review, canComplete, remainingPhase == nil,
              ownerID != nil, step(.acceptance).member == ownerID else { return }
        stage = .release
    }

    /// A manual receipt is distinct from both the offline verdict and an actual deploy action.
    @discardableResult mutating func recordRelease(_ review: UUID, version: String, target: String,
                                                   rollback: String, receipt: String) -> Bool {
        let values = [version,target,rollback,receipt].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        guard stage == .release, materialsApproved, reviewID == review, release == nil,
              values.allSatisfy({ (1...1000).contains($0.count) }) else { return false }
        release = ReleaseRecord(review: review, version: values[0], target: values[1],
                                rollback: values[2], receipt: values[3], recorded: Date())
        stage = .done
        return true
    }
}
