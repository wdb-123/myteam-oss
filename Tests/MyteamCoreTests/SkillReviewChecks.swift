import Foundation
import MyteamCore

@MainActor func checkSkillReview(_ modules: [Capability]) async throws {
    var state = Archive()
    state.live = true
    state.projects.capabilities = modules
    let folder = try makeDatabaseTestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    func join(_ name: String) throws -> Role {
        var form = EmployeeForm()
        (form.name, form.job, form.directory) = (name, name, folder.path)
        return try state.projects.upsert(form)
    }
    let hr = try join("HR-大黄"), finance = try join("财务-小黄"), colleague = try join("财务-小白")
    try checkTokenBook(state, hr, finance, folder)
    let chat = state.projects.submit("给财务评测 Skill，看看量价差异")
    expect(chat.count == 1 && chat.first?.assignment.role == hr && chat.first?.assignment.readOnly == true, "HR owns the review, not the named learner")
    guard let first = chat.first else { return }
    let draft = #"{"name":"量价核对","purpose":"核对销售收入","triggers":["量价差异","量价分解"],"guide":"先固定基期价。再复算总额。","cases":["核算量价差异，单价2数量3，现价4数量5","核算量价分解，销量缺失"]}"#
    let full = "[[1,1,1,1],[1,1,1,1]]", partial = "[[1,1,0,1],[1,1,1,1]]"
    func review(_ task: Assignment, a: String, b: String, swap: Bool = false, version: String = "test", cost: Int? = 1000,
                history: [SkillRun] = [], now: Date = Date(), revision: Bool = false) async throws -> SkillReview.Result {
        try await SkillReview.conduct(task, in: state.projects, swap: swap, download: { path in
            precondition(task.web == true && path.hasSuffix("/variance-analysis/SKILL.md"))
            return version
        }, history: history, now: now) { prompt in
            func answer(_ text: String, _ tokens: Int? = 1000) -> AgentReply {
                AgentReply(text: text, thread: UUID(), usage: tokens.flatMap { TokenUsage(input: $0 - 100, cached: 200, output: 100) })
            }
            precondition(!prompt.contains("receipt-"))
            if prompt.hasPrefix("你是 HR") {
                if revision {
                    precondition(prompt.contains("旧草案"))
                    return answer(draft.replacingOccurrences(of: "先固定基期价。再复算总额。", with: "按基期价复算。"))
                }
                return answer(draft)
            }
            if prompt.hasPrefix("独立盲评") {
                precondition(!prompt.contains("基期价") && prompt.contains("旧答卷") && prompt.contains("新答卷"))
                return answer("{\"a\":\(a),\"b\":\(b),\"reason\":\"核对结果\"}")
            }
            precondition(prompt.contains("销量缺失") && prompt.contains("项目成本核算"))
            return prompt.contains(revision ? "按基期价复算" : "固定基期价") ? answer("新答卷", cost) : answer("旧答卷")
        }
    }
    let tie = try await review(first.assignment, a: full, b: full)
    expect(tie.text.contains("未联网") && !tie.text.contains("myteam-skill"), "offline tie stays out of approvals")
    state.projects.finish(first, summary: tie.text)
    var routine = Routine.skillWatch(for: hr)
    routine.task += "优先量价差异"
    routine.folder = folder.path
    try routine.validate()
    let run = state.projects.begin(&routine)[0]
    expect(routine.web && routine.at == 540 && routine.days == [2] && run.assignment.readOnly == true, "weekly read-only watch")
    let cheap = try await review(run.assignment, a: full, b: full, cost: 900)
    expect(cheap.comparison?.passed == true && cheap.comparison?.total == 3900, "same score needs meaningful savings, full audit includes four calls")
    let expensive = try await review(run.assignment, a: partial, b: full, cost: 1200)
    expect(expensive.comparison?.passed == false && expensive.text.contains("多用 20.0%"), "more points at lower efficiency cannot pass")
    let missing = try await review(run.assignment, a: partial, b: full, cost: nil)
    expect(missing.comparison?.total == nil && !missing.text.contains("myteam-skill"), "missing usage never treated as zero")
    let regression = try await review(run.assignment, a: partial, b: "[[1,1,1,1],[0,1,1,1]]")
    expect(!regression.text.contains("myteam-skill"), "regression blocks promotion")
    do {
        _ = try await review(run.assignment, a: full, b: "[]")
        preconditionFailure("malformed scores")
    } catch is ClientError {}
    do {
        _ = try await SkillReview.conduct(run.assignment, in: state.projects, download: { _ in throw ClientError("offline") }) { _ in
            preconditionFailure("no model calls after a failed fetch")
        }
        preconditionFailure("fake successful fetch")
    } catch is ClientError {}
    let win = try await review(run.assignment, a: full, b: partial, swap: true)
    var book = Business()
    book.routines = [routine]
    state.projects.finish(run, summary: win.text)
    state.projects.settle(run, reply: win.text, problem: nil, in: &book)
    routine = book.routines![0]
    expect(routine.file == nil && routine.savedDay != nil && state.projects.openDecisions.count == 1, "real report and one approval after shuffled blind test")
    let work = Assignment(role: colleague, instruction: "量价分解")
    expect(state.projects.capabilities(for: work).isEmpty, "no use before approval")
    let next = state.projects.begin(&routine)[0]
    let unchanged = try await SkillReview.conduct(next.assignment, in: state.projects, download: { _ in "test" }) { _ in
        preconditionFailure("no model calls on unchanged file")
    }
    expect(unchanged.text.contains("未重复评测"), "fingerprint survives report round trip")
    let attempt = SkillRun(run: run, methods: modules, engine: .codex, usage: nil, comparison: expensive.comparison)
    let revised = try await review(next.assignment, a: partial, b: full, version: "updated")
    expect(revised.text.contains("同名草案") && !revised.text.contains("myteam-skill"), "changed source never replaces pending review")
    state.projects.finish(next, summary: revised.text)
    try state.approve(state.projects.openDecisions[0], among: modules)
    let enabled = state.projects.capabilities(for: work)
    expect(enabled.count == 1 && enabled[0].name == "量价核对" && state.projects.capabilities(for: Assignment(role: finance, instruction: "量价分解")) == enabled, "same duty shares approved method")
    let usage = TokenUsage.read(["input_tokens": 800, "cached_input_tokens": 600, "output_tokens": 200, "reasoning_output_tokens": 50], engine: .codex)
    expect(usage?.total == 1000 && usage?.cached == 600, "cache reads and reasoning are subsets")
    expect(TokenUsage.read(["input_tokens": 3, "output_tokens": 2, "cache_read_input_tokens": 5, "cache_creation_input_tokens": 4], engine: .claude)?.total == 14, "Claude cache is additional")
    expect(TokenUsage.read(["input_tokens": 3, "output_tokens": 2, "cached_input_tokens": 5], engine: .codex) == nil, "invalid counters")
    let job = state.projects.submit("量价分解", to: finance)[0]
    let second = state.projects.submit("量价分解", to: colleague)[0]
    let item = SkillRun(run: job, methods: enabled, engine: .codex, usage: usage)
    book.track(item)
    book.track(item)
    book.track(attempt)
    book.track(SkillRun(run: second, methods: enabled, engine: .codex, usage: usage))
    expect(book.skillRuns?.count == 3 && SkillReturn(book.skillRuns!).perThousand == nil, "deduplicate, no inferred earnings")
    try book.confirmYield(job.id, yuan: 80, evidence: "invoice-15")
    do {
        try book.confirmYield(second.id, yuan: 80, evidence: "Invoice-15")
        preconditionFailure("duplicate evidence")
    } catch is ClientError {}
    try book.confirmYield(second.id, yuan: 0, evidence: "invoice-16")
    let returns = SkillReturn(book.skillRuns!)
    expect(returns.perThousand == 40 && returns.count == 2 && returns.tokens == 2000, "confirmed zero included, review excluded")
    let roundTrip = try JSONDecoder().decode(Business.self, from: JSONEncoder().encode(book))
    expect(roundTrip.skillRuns == book.skillRuns, "review and attribution persistence")
    try book.confirmYield(second.id, yuan: nil, evidence: "")
    expect(SkillReturn(book.skillRuns!).perThousand == 80, "retract receipt")
    try state.use(nil, of: enabled[0].id, among: modules)
    expect(state.projects.capabilities(for: work).isEmpty, "rollback removes shared method")
    let retest = try await review(next.assignment, a: partial, b: full, history: [attempt], now: Date().addingTimeInterval(29 * 86400))
    expect(retest.comparison?.cases == expensive.comparison?.cases && retest.text.contains("上轮现行"), "retest on frozen cases with feedback")
    let now = Date().addingTimeInterval(29 * 86400)
    var samples = Business()
    var previousJob = job
    for i in 0..<6 {
        state.projects.finish(previousJob, summary: "完成")
        let task = state.projects.submit("量价分解", to: finance)[0]
        previousJob = task
        let recent = i < 3
        samples.track(SkillRun(run: task, methods: enabled, engine: .codex, usage: usage,
                              date: now.addingTimeInterval(recent ? -86400 : -32 * 86400)))
        try samples.confirmYield(task.id, yuan: recent ? 5 : 10, evidence: "receipt-\(i)")
    }
    let records = samples.skillRuns!
    expect(SkillReturn.priorities(Array(records.prefix(2)), now: now).isEmpty, "small samples do not steer retests")
    expect(SkillReturn.priorities(records, now: now).first?.tokens == 3000, "declining verified yield prompts follow-up")
    try state.use(enabled[0].version, of: enabled[0].id, among: modules)
    let previous = SkillRun(run: run, methods: modules, engine: .codex, usage: nil, comparison: win.comparison)
    let followup = try await review(next.assignment, a: full, b: full, cost: 850, history: [previous] + records, now: now, revision: true)
    expect(followup.text.contains("优先验证") && followup.text.contains("myteam-skill") &&
           state.projects.capabilities(for: work) == enabled, "poor returns trigger same-source revision, approval still required")
    try samples.confirmYield(records[0].id, yuan: 25, evidence: "receipt-0")
    expect(SkillReturn.priorities(samples.skillRuns!, now: now).isEmpty, "improved yield clears priority")
}

@MainActor private func checkTokenBook(_ initial: Archive, _ hr: Role, _ role: Role, _ folder: URL) throws {
    let cursor = TokenUsage.read(["inputTokens":38091, "cacheReadTokens":74752, "cacheWriteTokens":0,
                                  "outputTokens":1294, "reasoningTokens":688], engine: .cursor)
    expect(cursor?.total == 114137 && cursor?.cached == 74752, "Cursor includes cache once and reasoning in output")
    let total = TokenUsage(input: 198426, cached: 184330, output: 725)!
    let before = #"{"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":105743,"cached_input_tokens":93220,"output_tokens":364}}}}"#
    let turn = """
    {"type":"event_msg","payload":{"type":"task_started","turn_id":"B","started_at":123}}
    {"type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":198426,"cached_input_tokens":184330,"output_tokens":725}}}}
    """
    let start = Date(timeIntervalSince1970: 123)
    let delta = CodexTurnUsage.parse(Data((before + "\n" + turn).utf8), started:start, total:total)?.usage
    expect(delta == TokenUsage(input:92683, cached:91110, output:361), "resume uses the previous turn boundary")
    expect(CodexTurnUsage.parse(Data(turn.utf8), started:start, total:total)?.usage == nil, "no previous counter is unknown")
    var state = initial
    let id = UUID()
    let entry = TokenReceipt(message:id, role:role, engine:.codex, model:nil, activity:"private marker", usage:delta, failed:false)
    var book = TokenArchive()
    book.append(entry)
    book.append(entry)
    book.append(.init(message:id, role:role, engine:.claude, model:nil, activity:"失败", usage:nil, failed:true))
    let url = folder.appendingPathComponent("token-test.sqlite3")
    let db = try TeamDatabase(url:url)
    _ = try db.load()
    state.tokenArchive = book
    try db.save(state)
    book.append(.init(message:id, role:role, engine:.cursor, model:"sample", activity:"接手", usage:cursor, failed:false))
    state.tokenArchive = book
    try db.save(state)
    let loaded = try TeamDatabase(url:url).load()
    guard let restored = loaded.tokenArchive else { return expect(false, "usage survives restart") }
    let summary = TokenSummary(restored.receipts(id))
    expect(summary.count == 3 && summary.unknown == 1 && summary.total == 207181, "one row per attempt, no double count")
    expect(restored.recent(days:1, now:start).isEmpty, "period excludes later entries")
    let task = Assignment(role:hr, instruction:"查团队 Token 消耗")
    var recall = loaded.projects.recall(for:task, business:Business())
    recall?.includeTokenReport(restored, for:hr)
    let report = try recall?.search(["tokenDays":7]) ?? ""
    expect(report.contains(role.title) && report.contains("sample") && !report.contains("private marker"), "HR totals without transcript")
}
