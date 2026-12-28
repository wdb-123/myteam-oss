import Foundation

/// Steps start, ask, finish, fail and retry here; the stage follows from them.
extension Initiative {
    // MARK: Moving forward

    /// Work that can start now. Empty while a round is busy, failed or waiting for the user.
    public func ready() -> [Work] {
        // Nothing past demand research is handed out before a customer names a figure.
        if awaitsCommitment { return [] }
        for round in rounds {
            let open = round.map(step).filter { $0.status != .done && $0.status != .absent }
            if !open.isEmpty { return open.filter { $0.status == .waiting }.map(\.work) }
        }
        return []
    }

    private mutating func edit(_ work: Work, _ change: (inout Step) -> Void) {
        if let i = steps.firstIndex(where: { $0.work == work }) { change(&steps[i]) }
    }
    public mutating func started(_ work: Work, by member: Role, run: UUID) {
        edit(work) { ($0.status, $0.member, $0.run, $0.question, $0.result) = (.running, member.id, run, nil, "") }
    }
    mutating func refused(_ work: Work, reason: String) { edit(work) { $0.status = .failed; $0.result = reason } }
    /// The seat is empty. The decision card names it so that the gap is visible.
    public mutating func absent(_ work: Work) {
        let mandatory = phase != nil || work.required || work == .build
        edit(work) { $0.status = mandatory ? .failed : .absent; $0.result = "还没有\(work.duty)成员。" }
        settle()
    }
    /// The member stopped to ask. The step continues with the run that carries the answer.
    public mutating func asked(_ run: UUID, question: UUID) {
        if let work = steps.first(where: { $0.run == run })?.work { edit(work) { $0.status = .asking; $0.question = question } }
    }
    public mutating func answered(_ question: UUID, run: UUID) {
        if let work = steps.first(where: { $0.question == question })?.work { edit(work) { ($0.status, $0.run, $0.question) = (.running, run, nil) } }
    }
    public mutating func finished(_ run: UUID, result: String) {
        guard let work = steps.first(where: { $0.run == run && $0.status == .running })?.work else { return }
        if work == .research, let gap = Self.researchGap(result) ?? Self.ownEvidenceGap(result) {
            refused(work, reason: gap + "\n" + result)
            return
        }
        if work == .acceptance, trial != nil {
            let last = result.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines).last ?? ""
            if last.hasPrefix("【返工】"), correction == nil, evidence == nil {
                let fields = last.dropFirst(4).split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
                if fields.count == 2, let target = Work(rawValue: String(fields[0])), target != .acceptance,
                   execution.contains(target), step(target).status == .done {
                    correction = last
                    var review = step(work)
                    review.result = result
                    review.status = .done
                    correctionReview = review
                    var reset: Set<Work> = [target, .acceptance]
                    if target == .build { reset.formUnion([.operations, .purchaseCheck, .actualCost, .content, .leads]) }
                    if [.operations, .purchaseCheck, .actualCost].contains(target) { reset.formUnion([.content, .leads]) }
                    if target == .content { reset.insert(.leads) }
                    if let job = job(target), let phase {
                        for i in phase.jobs.indices where phase.jobs[i].priority > job.priority { reset.insert(.package(i)) }
                    }
                    for i in steps.indices where reset.contains(steps[i].work) { steps[i] = Step(work: steps[i].work) }
                    return
                }
            }
        }
        edit(work) { $0.status = .done; $0.result = result }
        settle()
    }
    /// Runs that stopped, were cancelled or were lost when the app quit.
    public mutating func lost(alive: Set<UUID>, questions: Set<UUID>) {
        for step in steps {
            let gone = step.status == .running && !alive.contains(step.run ?? UUID()) || step.status == .asking && !questions.contains(step.question ?? UUID())
            if gone { edit(step.work) { $0.status = .failed; $0.result = "没有完成。可以重试。" } }
        }
    }
    public mutating func supplementResearch(_ text: String, publicResearch: Bool = false) {
        guard stage == .preparing, steps.contains(where: { $0.work == .research && $0.status == .failed }) else { return }
        self.publicResearch = publicResearch ? true : nil
        researchNotes = String(text.prefix(8000))
        retry(.research)
    }
    public mutating func retry(_ work: Work) {
        guard [.preparing, .deciding, .running].contains(stage),
              steps.contains(where: { $0.work == work && ($0.status == .failed || $0.status == .absent) }) else { return }
        edit(work) { $0 = Step(work: work) }
        if stage == .running, work != .acceptance {
            edit(.acceptance) { $0 = Step(work: .acceptance) }
        }
        // A newly filled seat changes the numbers, so the costing and the proposal are redone.
        if stage == .deciding, work.review || work == .cost {
            stage = .preparing
            for later in [Work.cost, .proposal] where later != work { edit(later) { $0.status = .waiting; $0.result = "" } }
        }
    }
    private mutating func settle() {
        if stage == .preparing, Self.preparing.joined().allSatisfy({ [.done, .absent].contains(step($0).status) }) { stage = .deciding }
    }

    // MARK: The user's decision

    public mutating func approve(_ now: Date = Date()) { if stage == .deciding, strategy.allowsBuild { stage = .running; approved = now } }
    public mutating func drop() { if stage != .done { stage = .dropped } }
    public var canComplete: Bool {
        guard stage == .running else { return false }
        guard trial != nil else { return !execution.contains(.acceptance) || step(.acceptance).status == .done }
        return execution.allSatisfy { step($0).status == .done }
            && step(.acceptance).result.split(whereSeparator: \.isNewline).last?.trimmingCharacters(in: .whitespaces) == "【验收】通过"
    }
    public mutating func complete() { if canComplete && remainingPhase == nil { stage = .done } }
    /// Keeps the research; everything from the plan on is done again with the user's words.
    public mutating func revise(_ words: String) {
        guard stage == .deciding else { return }
        note = words
        stage = .preparing
        for work in Self.preparing.dropFirst().joined() { edit(work) { ($0.status, $0.run, $0.question, $0.result) = (.waiting, nil, nil, "") } }
    }
}
