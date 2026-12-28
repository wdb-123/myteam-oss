#if DEBUG
import Foundation
import MyteamCore

/// Exercise the actual queue, CLI contracts and persistence without contacting an agent service.
@MainActor func verifyTrial(_ dir: URL) async {
    let fm = FileManager.default
    let root = dir.appendingPathComponent("trial").resolvingSymlinksInPath()
    let target = root.appendingPathComponent("product")
    try! fm.createDirectory(at: target, withIntermediateDirectories: true)
    let tool = root.appendingPathComponent("trial-codex")
    let script = #"""
    #!/bin/sh
    set -eu
    test . -ef "$(dirname "$0")/product"
    input=$(cat)
    job=$(printf '%s' "$input" | sed -n '/^用户任务：/{n;p;q;}')
    id=$(uuidgen)
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --output-last-message) file=$2 ;;
            --sandbox) mode=$2 ;;
            resume) id=$2 ;;
        esac
        shift
    done
    echo "{\"type\":\"thread.started\",\"thread_id\":\"$id\"}"
    case "$job" in
        *统一验收*) test "$mode" = read-only
            case "$input" in
              *新增计时证据*) echo '【验收】通过' > "$file";;
              *"设计独立交付"*"销售独立交付"*"研发独立交付"*) echo '【验收】通过' > "$file";;
              *"营销独立交付"*"财务独立交付"*"运维独立交付"*) printf '%s\n' '## 下一阶段安排' '| 优先级 | 负责人 | 任务 |' '|---|---|---|' '| P1 | 财务 | 取得原始凭证后复核 |' '【验收】待核验' > "$file";;
              *) exit 1;;
            esac ;;
        *"P0 · 权限隔离"*) test "$mode" = workspace-write; echo 研发独立交付 > "$file" ;;
        *"P0 · 界面流程"*) test "$mode" = read-only; echo 设计独立交付 > "$file" ;;
        *"P0 · 查询条件"*) test "$mode" = read-only; echo 销售独立交付 > "$file" ;;
        *"P1 · 恢复验证"*) test "$mode" = workspace-write; echo 运维独立交付 > "$file" ;;
        *"P1 · 实操演示"*) test "$mode" = read-only; echo 营销独立交付 > "$file" ;;
        *"P1 · 投入核算"*) test "$mode" = read-only; echo 财务独立交付 > "$file" ;;
        *带队开发*) test "$mode" = workspace-write
            printf '%s\n' '分工' '```myteam-delegate' '工程师：复测并交付结果' '```' > "$file" ;;
        *复测并交付结果*) test "$mode" = workspace-write
            printf '%014000d尾标' 1 > "$file" ;;
        *同事已交回*) test "$mode" = workspace-write
            case "$input" in *尾标*) echo 研发实测 > "$file";; *) exit 1;; esac ;;
        *验证部署与运维*) test "$mode" = workspace-write
            case "$input" in *研发实测*) echo 部署复核 > "$file";; *) exit 1;; esac ;;
        *准备发布内容*) test "$mode" = read-only
            printf '%s\n' '初稿' '```myteam-ask' '问题：还需要确认目录吗？' '```' > "$file" ;;
        *本轮仅开展*) test "$mode" = read-only
            case "$input" in *先核对上面的本轮授权*) echo 宣传稿件 > "$file";; *) exit 1;; esac ;;
        *验收与汇总*) test "$mode" = read-only
            case "$input" in
                *补测第二次*部署复核*宣传稿件*) printf '%s\n' '## 下一阶段推进安排' '| 优先级 | 负责人 | 任务 |' '|---|---|---|' '| P0 | 研发 | 权限隔离 |' '| P0 | 产品经理 | 界面流程 |' '| P0 | 销售 | 查询条件 |' '| P1 | 运维 | 恢复验证 |' '| P1 | 市场 | 实操演示 |' '| P1 | 财务 | 投入核算 |' '【验收】通过' > "$file" ;;
                *部署复核*宣传稿件*) echo '【返工】build 补测第二次' > "$file" ;;
                *) exit 1 ;;
            esac ;;
        *) test "$mode" = read-only; echo 业务核验 > "$file" ;;
    esac
    """#
    try! script.write(to: tool, atomically: true, encoding: .utf8)
    try! fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
    let db = root.appendingPathComponent("app.sqlite3")
    let store = AppStore(storage: db)
    store.locate = { $0 == .codex ? tool : nil }
    store.signedIn = { _ in true }
    store.status = [.codex: "已登录"]
    for duty in ["研发", "产品", "运维", "市场", "销售", "采购", "财务", "工程师"] {
        var form = newMember(duty)
        form.directory = root.path
        form.engine = .codex
        if duty == "工程师" || duty == "运维" { form.unit = .engineering; form.lead = "研发" }
        try! store.saveEmployee(form)
    }
    var item = try! Initiative(goal: "离线协作回归", ownerID: store.member(for: .plan)!.id)
    item.record({ var buyer = Customer(); buyer.name = "示例客户"; return try! Initiative.Commitment(customer: buyer, level: .committed, amount: 299, decider: "采购负责人", due: Date(timeIntervalSince1970: 0), proof: "访谈/试点.md") }())
    while !item.ready().isEmpty {
        for work in item.ready() {
            let id = UUID()
            item.started(work, by: store.member(for: work)!, run: id)
            item.finished(id, result: work == .research ? "【竞品】示例甲 | https://a.example.org | 批量导入缺逐行记录\n【竞品】示例乙 | https://b.example.org | 单行核对耗时\n【现有用户】无 | 已查客户和工单记录 | 先在采购社群找试点\n【现有产品】无 | 已查产品记录 | 新产品\n【用户证据】合成访谈，付费待验证\n【差异】用同批数据核对异常留痕\n【需求来源】访谈/甲.md | 采购每周手工核价三次\n【需求来源】反馈/乙.md | 报价员逐项查找原表\n【投入】已承诺试点 | 访谈/试点.md | 采购负责人约定周二提供脱敏清单" : work == .proposal ? "【判断】开发 | 现有模板无法回溯，先验证试点\n【市场】采购主管审批 | 访谈两家，市场规模未知 | 现有表格缺来源追溯\n【定价】按批99元或按月199元 | 试点报价假设 | 每月贡献100元，68份回本 | 两家拒绝就停\n【宣发】采购社群 | 漏项和耗时引导试用 | 一周零投放 | 三条有效线索无试用则停" : "立项准备完成")
        }
    }
    try! store.updateBusiness { $0.initiatives = [item] }
    try! store.projectSession.startTrial(item.id, directory: target.path, objective: "独立复核")
    for _ in 0..<600 where store.running { try? await Task.sleep(for: .milliseconds(50)) }
    let final = store.projects[0]
    precondition(final.canComplete && final.correction != nil && store.workspace.openDecisions.isEmpty, "\(final.steps.filter { $0.status == .failed }.map(\.work))")
    precondition(store.workspace.runs.filter { $0.employee == "工程师" }.count == 2)
    precondition(store.workspace.roles.values.allSatisfy { $0.thread == nil && $0.access == .workspaceWrite })
    await store.waitForSaves()
    let reopened = AppStore(storage: db)
    precondition(reopened.projects == [final] && reopened.business.products.count == 1)
    let plan = store.projectSession.phasePlan(final)!
    precondition(plan.jobs.count == 6 && plan.urgent.count == 3 && plan.reviewer == final.ownerID)
    precondition(store.attentionEvents.contains { $0.id == "project-\(final.id)" })
    var discarded = final
    discarded.dismissPhase(plan.source)
    precondition(store.projectSession.phasePlan(discarded) == nil)
    var all = try! store.workspace.approvedPhase(plan, in: final, urgentOnly: false)
    precondition(all.execution.count == 7 && all.ready().count == 3 && all.remainingPhase == nil)
    for work in all.ready() {
        let id = UUID()
        all.started(work, by: store.workspace.projectMember(for: work, in: all)!, run: id)
        all.finished(id, result: "已交付")
    }
    precondition(all.ready().count == 3 && !all.ready().contains(.acceptance))
    // No self-acceptance, even when the reviewer was assigned a task.
    var changed = plan
    changed.jobs.reverse()
    precondition((try? store.workspace.approvedPhase(changed, in: final, urgentOnly: false)) == nil)
    for work in all.ready() {
        let id = UUID()
        all.started(work, by: store.workspace.projectMember(for: work, in: all)!, run: id)
        all.finished(id, result: "已交付")
    }
    precondition(all.ready() == [.acceptance])
    let reviewID = UUID()
    all.started(.acceptance, by: store.workspace.projectMember(for: .acceptance, in: all)!, run: reviewID)
    all.finished(reviewID, result: "【返工】task1 缺少测试依据")
    precondition(!all.canComplete && all.ready() == [.package(0)] && all.step(.package(3)).status == .waiting)
    for urgentOnly in [true,false] {
        let current = store.projectSession.phasePlan(store.projects[0])!
        let before = store.workspace.runs.count
        try! store.projectSession.approvePhase(current, urgentOnly: urgentOnly)
        precondition((try? store.projectSession.approvePhase(current, urgentOnly: urgentOnly)) == nil)
        for _ in 0..<600 where store.running { try? await Task.sleep(for: .milliseconds(50)) }
        let round = store.projects[0]
        precondition(round.canComplete == urgentOnly && round.step(.acceptance).member == plan.reviewer, "\(round.steps.filter { $0.status == .failed }.map(\.work))")
        precondition(store.workspace.runs.count == before + 4)
        for work in round.execution where work != .acceptance {
            let step = round.step(work)
            precondition(step.member == round.job(work)?.member && step.run != round.step(.acceptance).run)
            precondition(store.workspace.events.contains { $0.runs?.contains(step.run!) == true && $0.parent == plan.source })
        }
        precondition((store.projectSession.phasePlan(round) != nil) == urgentOnly)
        var closing = round
        closing.complete()
        closing.enterReleaseReview(round.reviewID!)
        precondition(closing.stage == .running)
        if !urgentOnly {
            precondition(round.previousRounds?.last?.first?.archivedTitle?.contains("权限隔离") == true)
        }
        await store.waitForSaves()
        precondition(AppStore(storage: db).projects == [round])
    }
    let waiting = store.projects[0]
    let before = store.workspace.runs.count
    precondition(waiting.needsCloseout && waiting.step(.acceptance).result.contains("取得原始凭证"))
    precondition(store.projectSession.phasePlan(waiting) == nil && (try? store.projectSession.approvePhase(plan, urgentOnly: false)) == nil)
    store.projectSession.decide(waiting.id) { $0.parkRound(waiting.reviewID!) }
    await store.waitForSaves()
    precondition(AppStore(storage: db).projects.first?.stage == .parked)
    precondition(!store.attentionEvents.contains { $0.id == "project-\(waiting.id)" })
    store.projectSession.decide(waiting.id) { $0.resumeReview(waiting.reviewID!) }
    precondition(store.workspace.runs.count == before)
    try! store.projectSession.reviewEvidence(waiting, note: "新增计时证据")
    precondition((try? store.projectSession.reviewEvidence(waiting, note: "再次点击")) == nil)
    for _ in 0..<600 where store.running { try? await Task.sleep(for: .milliseconds(50)) }
    let reviewed = store.projects[0]
    precondition(reviewed.canComplete && reviewed.step(.acceptance).member == plan.reviewer)
    precondition(store.workspace.runs.count == before + 1 && reviewed.priorReviews?.last?.run == waiting.reviewID)
    precondition(store.projectSession.phasePlan(reviewed) == nil)
    print("PASS: park, no recurring dispatch, owner-only evidence review and stale approval rejected")
    print("PASS: phase preview, P0 approval, duplicate rejection, P1, owner delivery and unified acceptance")
    print("PASS: project dispatch, CLI grants, self-review, rework, acceptance and reload")
}
#endif
