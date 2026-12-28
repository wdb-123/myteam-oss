import Foundation
import MyteamCore

@MainActor func checkProjectSkills(_ modules: [Capability]) throws {
    var team = Workspace(live: true)
    team.capabilities = modules
    func add(_ name: String, lead: String? = nil) throws -> Role {
        var form = EmployeeForm()
        form.name = name
        form.job = name
        form.directory = FileManager.default.currentDirectoryPath
        form.lead = lead
        if lead != nil || name.hasPrefix("研发") { form.unit = .engineering }
        return try team.upsert(form)
    }
    let hr = try add("HR-大黄")
    let product = try add("产品-小红")
    let engineer = try add("研发-小黑")
    let data = try add("数据工程-阿数", lead: engineer.id)
    let ops = try add("平台运维-阿维", lead: engineer.id)
    let mech = try add("机械设计-阿械", lead: engineer.id)
    expect(mech.duty == "机械设计", "mechanical designer has its own duty")
    let expert = try add("机械专家-维克托", lead: engineer.id)
    expect(expert.duty == "机械设计" && expert.shortName == "维克托"
           && team.capabilities(for: Assignment(role: expert, instruction: "用 Blender 建一个外壳")).map(\.id) == ["blender-modeling"], "any 机械 title shares the modeling method")
    expect(team.capabilities(for: Assignment(role: mech, instruction: "用 Blender 做个电机支架")).map(\.id) == ["blender-modeling"], "modeling request picks the Blender method")
    expect(team.capabilities(for: Assignment(role: engineer, instruction: "用 Blender 做个电机支架")).allSatisfy { $0.id != "blender-modeling" }, "Blender method stays with mechanical design")
    expect(team.capabilities(for: Assignment(role: mech, instruction: "做夹具"), projectWork: .build, canWrite: true).map(\.id) == ["blender-modeling"]
           && team.capabilities(for: Assignment(role: mech, instruction: "做夹具"), projectWork: .build).isEmpty, "project modeling needs write access")
    for name in ["市场-小蓝","销售-小黄","财务-小白","采购-小美"] { _ = try add(name) }
    let extra = try add("法务-小王")
    expect(team.skillManager(watch: nil) == hr && team.skillCheckRequest(extra.duty).contains("加一个能力"), "HR owns gaps for custom jobs")
    var project = try Initiative(goal: "修复回归问题并整理线索", ownerID: product.id)
    let plans = team.projectPlan(project, history: [])
    expect(plans.count == project.steps.count && plans.allSatisfy {
        !$0.methods.isEmpty && $0.methods.count <= 2 && $0.recorded == nil
    }, "standard project stages all have an applicable guide, not fabricated history")
    for plan in plans {
        expect(plan.methods.allSatisfy { $0.duty == plan.duty && $0.connector == nil && $0.stage == .ready }, "on-duty project skills only")
    }
    expect(plans.first { $0.id == .operations }?.member == ops, "actual ops seat")
    expect(team.projectReviewDuties([project], history: []).first == "产品", "review follows next project step")
    let task = Assignment(role: engineer, instruction: "修复 bug")
    expect(team.capabilities(for: task, projectWork: .package(0)).map(\.id) == ["engineering-delivery"], "no code method for read-only work")
    expect(team.capabilities(for: task, projectWork: .package(0), canWrite: true).contains { $0.id == "bug-fix" }, "authorized package adds method")
    expect(team.capabilities(for: Assignment(role: hr, instruction: "招聘新员工"), projectWork: .package(1)).map(\.id) == ["hr-matrix"], "project text cannot trigger hiring")
    let run = team.begin(.build, of: &project, with: engineer)[0]
    let delegated = team.delegate(.init(member: data, task: "核对合成数据和导出结果"), from: run)!.started[0]
    expect(team.projectParent(of: delegated, in: [project])?.id == project.id, "project attribution from dispatch")
    let methods = team.capabilities(for: delegated.assignment, projectWork: .build)
    expect(methods.map(\.id) == ["data-check"], "delegate receives its own methods")
    let record = SkillRun(run: run, methods: team.capabilities(for: run.assignment, projectWork: .build), engine: .codex,
                          usage: nil, projectID: project.id, work: .build)
    let loaded = try JSONDecoder().decode(SkillRun.self, from: JSONEncoder().encode(record))
    expect(team.projectPlan(project, history: [loaded]).first { $0.id == .build }?.recorded == record, "project skill receipt round trip")
    expect(team.skillCheckRequest("产品", work: .acceptance).contains("项目风险预演"), "HR targets the right project method")
    let method = try CapabilityRequest.reading("""
    新岗位能力，同意后启用：
    名称：风险倒推
    岗位：产品
    用途：排查风险（参考 pre-mortem · 0e5d92bd）
    作用：分析资料、起草
    触发词：上线预演
    需要资料：无
    示例任务：做一次上线预演
    工作方法：
    写明阻塞项和最晚复验日期。
    """)
    var shelf = CapabilityShelf()
    try shelf.add(method, by: hr.id, among: modules)
    team.capabilities = shelf.over(modules)
    let accept = Assignment(role: product, instruction: "统一验收")
    let paired = team.capabilities(for: accept, projectWork: .acceptance)
    expect(paired.map(\.name) == ["产品交付与验收", "风险倒推"], "approved skill follows project step without a keyword")
    try shelf.use(nil, of: paired[1].id)
    team.capabilities = shelf.over(modules)
    expect(team.capabilities(for: accept, projectWork: .acceptance).count == 1, "disabled methods stay out of projects")
    let request = team.skillCheckRequest("财务")
    let audit = team.submit(request, to: hr, automatic: true, web: false)[0].assignment
    expect(team.reviewMethod(for: audit) != nil && audit.readOnly == true && audit.web != true && audit.context == nil, "isolated HR check")
    _ = try add("HR-小花")
    expect(team.skillManager(watch: nil) == nil && team.skillManager(watch: Routine.skillWatch(for: hr)) == hr, "HR watch owner is authoritative")
}
