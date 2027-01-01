import Foundation
import MyteamCore

let strategyFixture = "【判断】开发 | 现有模板无法回溯，先验证试点\n【市场】采购主管审批 | 访谈两家，市场规模未知 | 现有表格缺来源追溯\n【定价】按批99元或按月199元 | 试点报价假设 | 每月贡献100元，68份回本 | 两家拒绝就停\n【宣发】采购社群 | 漏项和耗时引导试用 | 一周零投放 | 三条有效线索无试用则停"

/// A customer who named a figure, a decider and a date.
func pledge(_ level: Initiative.Commitment.Level = .committed) -> Initiative.Commitment {
    var buyer = Customer()
    buyer.name = "示例客户"
    if level == .deposit { buyer.received = 100 }
    return try! Initiative.Commitment(customer: buyer, level: level, amount: level == .verbal ? nil : 299,
                                      decider: "采购负责人", due: Date(timeIntervalSince1970: 0), proof: "访谈/试点.md")
}

func checkProductStrategy(_ research: String) {
    func allows(_ sources: String, _ plan: String = strategyFixture, funded: Bool = true) -> Bool {
        Initiative.Strategy(research: sources, proposal: plan, funded: funded).allowsBuild
    }
    precondition(allows(research))
    // A member's line about investment is shown to the user. It never opens the gate by itself.
    let unconfirmed = Initiative.Strategy(research: research, proposal: strategyFixture, funded: false)
    precondition(!unconfirmed.allowsBuild && unconfirmed.claim?.contains("已承诺试点") == true && unconfirmed.gaps.count == 1)
    precondition(allows(research.replacingOccurrences(of: "已承诺试点", with: "未验证")))
    precondition(Initiative.Strategy(research: research.replacingOccurrences(of: "已承诺试点", with: "未验证"), proposal: strategyFixture, funded: true).claim == nil)
    var buyer = Customer()
    buyer.name = "示例客户"
    func refused(_ level: Initiative.Commitment.Level, amount: Decimal? = 299, decider: String = "老板", due: Date? = Date(), proof: String = "合同.pdf") -> Bool {
        (try? Initiative.Commitment(customer: buyer, level: level, amount: amount, decider: decider, due: due, proof: proof)) == nil
    }
    precondition(!refused(.committed) && refused(.committed, amount: nil) && refused(.committed, amount: 0) &&
                 refused(.committed, decider: " ") && refused(.committed, due: nil) && refused(.committed, proof: ""))
    precondition(!refused(.verbal, amount: nil, decider: "", due: nil, proof: "") && refused(.deposit))
    precondition((try? Initiative.Commitment(customer: Customer(), level: .verbal)) == nil)
    buyer.received = 100
    precondition(!refused(.deposit, due: nil))
    for decision in ["验证","停止"] {
        precondition(!allows(research, strategyFixture.replacingOccurrences(of: "开发", with: decision)))
    }
    for tag in ["【市场】","【定价】","【宣发】","【判断】"] {
        let missing = strategyFixture.components(separatedBy: "\n").filter { !$0.hasPrefix(tag) }.joined(separator: "\n")
        precondition(!allows(research, missing))
    }
    precondition(!allows(research, strategyFixture.replacingOccurrences(of: "两家拒绝就停", with: "未知")))
    let variants = research.replacingOccurrences(of: "访谈/甲.md", with: "https://www.example.com/post/")
                           .replacingOccurrences(of: "反馈/乙.md", with: "https://example.com/post?utm_medium=copy#ref")
    precondition(!allows(variants))
    let repost = research.replacingOccurrences(of: "访谈/甲.md", with: "https://www.reddit.com/r/example/comments/test123/topic/")
                         .replacingOccurrences(of: "反馈/乙.md", with: "https://old.reddit.com/r/example/comments/test123/topic/comment2/")
    precondition(!allows(repost))
    print("PASS: independent sources, confirmed commitment, counterevidence, pricing and launch checks")
}

func checkDiscovery(_ original: Workspace, planner: Role, modules: [Capability]) throws {
    var team = original
    var online = try Initiative(goal: "用户在哪里遇到困难", ownerID: planner.id, publicResearch: true)
    let task = team.begin(.research, of: &online, with: planner)[0].assignment
    precondition(task.web == true && task.readOnly == true && team.lineup(for: task) == [.claude, .codex])
    precondition(task.context!.contains("公开网页") && !task.context!.contains("只用已有资料"))
    let method = team.capabilities(for: task, projectWork: .research)
    precondition(method.map(\.id) == ["product-discovery"] && method[0].guide.contains("reddit.com"))
    team = original
    var local = try Initiative(goal: "用户在哪里遇到困难", ownerID: planner.id)
    let offline = team.begin(.research, of: &local, with: planner)[0]
    precondition(offline.assignment.web == nil && offline.assignment.readOnly == true && offline.assignment.context!.contains("只用已有资料"))
    local.finished(offline.id, result: "无法验证")
    local.supplementResearch("查证公开资料", publicResearch: true)
    precondition(local.searchesPublicSources)
    let note = "低频换价先查实施商已有的批量导入功能"
    let request = try method[0].addingDiscoveryLesson(note)
    var library = CapabilityShelf()
    try library.add(request, by: nil, among: modules)
    let restored = try JSONDecoder().decode(CapabilityShelf.self, from: JSONEncoder().encode(library))
    team.capabilities = restored.over(modules)
    let updated = team.capabilities(for: task, projectWork: .research)[0]
    precondition(updated.guide.contains(note) && updated.version == 1)
    precondition((try? updated.addingDiscoveryLesson(note)) == nil && (try? updated.addingDiscoveryLesson("一行\n另一行")) == nil)
    try library.use(nil, of: updated.id)
    team.capabilities = library.over(modules)
    precondition(team.capabilities(for: task, projectWork: .research) == method)
    print("PASS: research consent, read-only execution, shared playbook persistence and rollback")
}
