import Foundation

/// One product idea on its way from demand to customers. The steps run by themselves;
/// the user decides once whether to do it, and everything outside the team stays a draft until the user sends it.
///
/// The rest lives next to this file: `InitiativeWork.swift` (kinds of step), `InitiativeProgress.swift`
/// (moving forward and the user's decision), `InitiativeBriefs.swift` (what each member is told),
/// `InitiativeFigures.swift` (days, cost, `Estimate`) and `WorkspaceProjects.swift` (who takes a step).
public struct Initiative: Identifiable, Equatable, Codable, Sendable {
    public enum Stage: String, Codable, Sendable { case preparing = "准备立项", deciding = "等你立项", running = "执行中", parked = "阶段已收尾", release = "上线评审", done = "已完成", dropped = "不做" }
    public enum Status: String, Codable, Sendable { case waiting, running, asking, done, failed, absent }
    public struct Step: Identifiable, Equatable, Codable, Sendable {
        public var id: Work { work }
        public let work: Work
        public internal(set) var status = Status.waiting
        public internal(set) var member: String?
        public internal(set) var run: UUID?
        public internal(set) var question: UUID?
        public internal(set) var result = ""
        public internal(set) var archivedTitle: String?
        public var estimate: Estimate? { Estimate(result) }
    }
    /// Content the user has published. Leads are counted from the customer file, never typed twice.
    public struct Post: Identifiable, Equatable, Codable, Sendable {
        public let id: UUID
        public var platform = ""
        public var link = ""
        public var views: Int?
        public init(platform: String, link: String = "", views: Int? = nil) { id = UUID(); self.platform = platform; self.link = link; self.views = views }
    }

    public let id: UUID
    public let created: Date
    /// Keep the chosen product owner across queues, decisions and app restarts.
    public let ownerID: String?
    public let sourceRun: UUID?
    public var goal: String
    public internal(set) var stage = Stage.preparing
    public internal(set) var steps: [Step]
    /// What the user asked to change before deciding.
    public internal(set) var note = ""
    public internal(set) var approved: Date?
    public internal(set) var trial: ProjectTrial?
    public internal(set) var correction: String?
    public internal(set) var correctionReview: Step?
    public internal(set) var previousRounds: [[Step]]?
    public internal(set) var phase: PhasePlan?
    public internal(set) var remainingPhase: PhasePlan?
    public internal(set) var dismissedPhase: UUID?
    public internal(set) var evidence: String?
    public internal(set) var priorReviews: [Step]?
    public internal(set) var release: ReleaseRecord?
    public internal(set) var materials: MaterialReview?
    public internal(set) var researchNotes: String?
    /// Payment commitments the user confirmed. See `funded`.
    public internal(set) var commitments: [Commitment]?
    /// Applies only to the initial research step and its retries. Old projects remain offline.
    public internal(set) var publicResearch: Bool?
    public var searchesPublicSources: Bool { stage == .preparing && trial == nil && publicResearch == true }
    public var posts: [Post] = []

    /// Rounds of work. Everything in a round may run at the same time and sees the results of earlier rounds.
    static let preparing: [[Work]] = [[.research], [.plan], [.tech, .supply, .market, .sales], [.cost], [.proposal]]
    // Existing projects keep their original steps. Opening an archive must never schedule new work.
    var running: [[Work]] {
        if let phase {
            var groups = [[Work]]()
            for priority in ["P0","P1","P2"] {
                let jobs = phase.jobs.indices.filter { phase.jobs[$0].priority == priority }
                let readers = jobs.filter { !phase.jobs[$0].writes }.map(Work.package)
                let writers = jobs.filter { phase.jobs[$0].writes }.map(Work.package)
                if !jobs.isEmpty { groups.append(readers + writers.prefix(1)) }
                groups += writers.dropFirst().map { [$0] }
            }
            return groups + [[.acceptance]]
        }
        return [[.build], [.operations, .purchaseCheck, .actualCost], [.content], [.leads], [.acceptance]].map { round in
            round.filter { work in steps.contains { $0.work == work } }
        }
    }
    public var execution: [Work] { Array(running.joined()) }
    var rounds: [[Work]] { stage == .preparing ? Self.preparing : stage == .running ? running : [] }

    public init(goal: String, created: Date = Date(), ownerID: String? = nil, sourceRun: UUID? = nil, publicResearch: Bool = false) throws {
        let text = goal.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (4...2_000).contains(text.count) else { throw ClientError("请用一两句话写清想做什么、给谁用。") }
        id = UUID()
        self.created = created
        self.ownerID = ownerID
        self.sourceRun = sourceRun
        self.publicResearch = publicResearch ? true : nil
        self.goal = text
        steps = Work.standard.filter { $0 != .purchaseCheck && $0 != .actualCost }.map { Step(work: $0) }
    }

    /// A suggestion opens an editable brief only. The user starts the workflow from the roster preview.
    public static func requestedGoal(_ text: String) -> String? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if words.hasPrefix("立项：") || words.hasPrefix("立项:") {
            return words.dropFirst(3).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let compact = words.filter { !$0.isWhitespace }
        guard !compact.contains("？"), !compact.contains("?"),
              !["不要","别立","暂不","不需要","先不","不用","只讨论","如何","怎么","是否","能否","为什么","假设","如果","取消","暂停","停止"].contains(where:compact.contains) else { return nil }
        let start = ["立一个项目","立个项目","创建项目","新建项目","启动项目","发起项目","立项","拉起项目"].contains(where:compact.contains)
        let coordinate = ["组织","分配","安排","分工","牵头","协调","协作","带队"].contains(where:compact.contains)
        let crossTeam = ["技术","研发","开发","写代码"].contains(where:compact.contains)
            && ["市场","宣发","宣传","推广"].contains(where:compact.contains)
        guard (start && (coordinate || crossTeam || compact.contains("产品导入"))) ||
              (coordinate && crossTeam) else { return nil }
        return words
    }

    public var title: String {
        let line = goal.split(whereSeparator: \.isNewline).first.map(String.init) ?? goal
        return line.count > 24 ? line.prefix(24) + "…" : line
    }
    public func step(_ work: Work) -> Step { steps.first { $0.work == work }! }
}
