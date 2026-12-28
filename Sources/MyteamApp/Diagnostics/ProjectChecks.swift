import SwiftUI
import MyteamCore

extension LaunchMyteam {
    /// A whole project through the real store: demand, reviews, decision, a lead with helpers, content and leads.
    @MainActor static func verifyProject(_ dir: URL) async {
        let home = dir.appendingPathComponent("project").resolvingSymlinksInPath()
        try! FileManager.default.createDirectory(at: home.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let tool = dir.appendingPathComponent("project-claude"), log = dir.appendingPathComponent("project-log")
        let body = #"""
        #!/bin/sh
        P=$(cat); T=$(printf "%s" "$P" | sed -n "/^用户任务：/,\$p"); ARGS="$*"; ID=$(uuidgen | tr A-Z a-z)
        while [ $# -gt 0 ]; do [ "$1" = --resume ] && ID=$2; shift; done
        say() { echo "$1" >> "LOG"; printf '{"type":"result","subtype":"success","is_error":false,"session_id":"%s","result":"%s"}\n' "$ID" "$2"; exit 0; }
        has() { case "$P" in *"$1"*) return 0;; esac; return 1; }
        job() { case "$T" in *"$1"*) return 0;; esac; return 1; }
        case "$ARGS" in *acceptEdits*) W=write;; *) W=read;; esac
        job '你是助手「查代码」' && say "helper $W" '入口在 main.swift'
        job '你是助手「写测试」' && { echo 'helper broke' >> "LOG"; exit 1; }
        job '助手已完成。' && { has '入口在 main.swift' && has '没有完成，这部分请你自己处理' && say "lead $W" '最小版本完成，已自测'; }
        job '· 带队开发。' && say "build $W" '先分工。\n```myteam-squad\n查代码：找出程序入口和相关文件\n写测试：设计三条测试并说明依据\n```'
        job '我的决定：国内' && say plan '计划：先服务国内电商'
        case "$ARGS" in
            *WebSearch*) job '· 找需求。' && has '最可能推翻机会' && ! has 'myteam-collect' && [ "$W" = read ] || exit 1;;
            *) if job '· 找需求。'; then exit 1; fi;;
        esac
        job '· 找需求。' && say research '【竞品】示例甲 | https://a.example.org | 批量导入缺逐行记录\n【竞品】示例乙 | https://b.example.org | 单行核对耗时\n【现有用户】无 | 已查客户和工单记录 | 先在采购社群找试点\n【现有产品】无 | 已查产品记录 | 新产品\n【用户证据】合成访谈，付费待验证\n【差异】用同批数据核对异常留痕\n【需求来源】访谈/甲.md | 采购每周手工核价三次\n【需求来源】反馈/乙.md | 报价员逐项查找原表\n【投入】已承诺试点 | 访谈/试点.md | 采购负责人约定周二提供脱敏清单\n三个人已经在付费'
        job '· 产品计划。' && { has '三个人已经在付费' && say ask '计划初稿\n\n```myteam-ask\n问题：先做国内还是海外？\n选项：国内\n选项：海外\n```'; }
        job '· 评估方案和工期。' && [ "$W" = read ] && has '计划：先服务国内电商' && say tech '可以做\n【评审】工期：10 天；成本：3000 元；结论：支持'
        job '· 评估获客。' && say market '可以试\n【评审】工期：3 天；成本：500 元；结论：有条件支持'
        job '· 评估成交。' && say sales '价格偏高\n【评审】工期：未知；成本：0 元；结论：反对'
        job '· 核算成本。' && { has '采购' && say cost '合计\n【评审】工期：10 天；成本：3,600 元；结论：有条件支持'; }
        job '· 写立项书。' && { has '价格偏高' && say proposal '【判断】开发 | 现有模板无法回溯，先验证试点\n【市场】采购主管审批 | 访谈两家，市场规模未知 | 现有表格缺来源追溯\n【定价】按批99元或按月199元 | 试点报价假设 | 每月贡献100元，68份回本 | 两家拒绝就停\n【宣发】采购社群 | 漏项和耗时引导试用 | 一周零投放 | 三条有效线索无试用则停'; }
        job '· 验证部署与运维。' && has '最小版本完成，已自测' && has '你是 Myteam 的 平台运维-云' && say ops '本地验证完成'
        job '· 验收与汇总。' && has '本地验证完成' && has '三篇草稿' && has '跟进消息' && say accepted '产品已核对'
        job '· 准备发布内容。' && has '宣传方案' && has '本地验证完成' && say content '三篇草稿'
        job '· 准备线索跟踪。' && { has '三篇草稿' && say leads '跟进消息'; }
        echo unexpected >> "LOG"; exit 1
        """#.replacingOccurrences(of: "LOG", with: log.path)
        try! body.write(to: tool, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        func seen() -> [String] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        let file = dir.appendingPathComponent("project.sqlite3")
        let store = AppStore(storage: file)
        store.locate = { $0 == .claude ? tool : nil }
        store.signedIn = { _ in true }
        store.status = [.claude: "已登录"]
        func settle() async { for _ in 0..<600 where store.running { try? await Task.sleep(for: .milliseconds(50)) } }
        func hire(_ duty: String, write: Bool = false) {
            var form = newMember(duty)
            form.engine = .claude
            form.directory = home.path
            if write { form.access = .workspaceWrite }
            let role = try! store.saveEmployee(form)
            precondition(role.duty == duty, "\(duty) is recognised as \(role.duty)")
        }
        for duty in ["市场", "销售", "财务"] { hire(duty) }
        hire("研发", write: true)
        precondition((try? store.projectSession.launch("给小电商做对账工具")) == nil && store.projects.isEmpty, "product has to lead")
        hire("产品")
        var ops = newMember("运维")
        ops.name = "平台运维-云"
        ops.directory = home.path
        ops.engine = .claude
        ops.lead = "研发"
        let operatorRole = try! store.saveEmployee(ops)
        store.draft = "立项：给小电商做对账工具"
        store.send()
        precondition(store.page == .projects && store.newProject == "给小电商做对账工具" && store.draft.isEmpty && !store.running, "the form opens first")
        let product = store.member(for: .plan)!
        let request = "可以的，可以立一个项目，然后把这个产品项目拉起来！ 组织好技术和市场，完善好当前myteam 的功能和项目！ 你用产品导入的流程完成这次任务 。"
        store.draft = "@产品经理 " + request
        precondition(store.projectGoal(store.draft) == request)
        store.filterGroup(operatorRole)
        precondition(store.projectGoal(request) == nil)
        store.filterGroup(product)
        store.draft = request
        store.send()
        precondition(store.newProject == request && store.projects.isEmpty && !store.running)
        store.cancelProjectPreview()
        precondition(store.draft == request && store.onDesk && store.projectGoal(request) == nil)
        store.draft = ""
        store.prepareProject(request, owner: product)
        let id = try! store.projectSession.launch(store.newProject!, publicResearch: true)
        precondition((try? store.projectSession.launch(request)) == nil)
        await settle()
        // Demand research is back. Nothing else is handed out until the user records who pays what.
        precondition(store.projects[0].awaitsCommitment && seen() == ["research"] && store.focus?.action == .project(id, "记录付费承诺"), "\(seen())")
        store.projectSession.decide(id) { $0.record({ var buyer = Customer(); buyer.name = "示例客户"; return try! Initiative.Commitment(customer: buyer, level: .committed, amount: 299, decider: "采购负责人", due: Date(timeIntervalSince1970: 0), proof: "访谈/试点.md") }()) }
        await settle()
        precondition(store.projects[0].step(.plan).status == .asking && seen() == ["research", "ask"], "\(seen()) \(store.projects[0].step(.plan)) \(store.workspace.openDecisions)")
        precondition(store.focus?.action == .project(id, "查看问题"))
        precondition(store.answer(store.workspace.openDecisions[0], with: "国内"))
        await settle()
        var item = store.projects[0]
        precondition(item.stage == .deciding && item.cost == 3600 && item.days == 10 && item.absentDuties == ["采购"], "\(item.stage) \(seen())")
        precondition(store.focus?.action == .project(id, "看立项书"))
        precondition(item.step(.sales).estimate?.verdict == .oppose && item.step(.sales).estimate?.days == nil)
        precondition(!seen().contains { $0.hasPrefix("build") }, "nothing is built before the decision")
        precondition(!store.workspace.events.contains { if case .user(let text) = $0.kind { text.contains("项目「") } else { false } }, "the chat never puts words in the user's mouth")
        store.projectSession.decide(id) { $0.approve() }
        await settle()
        item = store.projects[0]
        precondition(item.step(.leads).status == .done && item.step(.build).result.contains("带了 2 名助手") && item.step(.build).result.contains("其中 1 名没有完成"), "\(item.step(.build)) \(seen())")
        precondition(store.focus?.action == .project(id, "看交付"))
        precondition(item.ownerID == product.id && item.step(.operations).member == operatorRole.id)
        precondition(item.step(.acceptance).member == product.id && item.step(.acceptance).status == .done && seen().last == "accepted", "\(seen())")
        for (child, parent) in [(Initiative.Work.tech, Initiative.Work.plan), (.market, .plan), (.build, .proposal), (.content, .proposal), (.operations, .build)] {
            let event = store.workspace.events.first { $0.runs?.contains(item.step(child).run!) == true }
            precondition(event?.by == item.step(parent).member && event?.parent == item.step(parent).run)
        }
        precondition(seen().contains("helper read") && seen().contains("build write") && seen().contains("lead write") && !seen().contains("unexpected"), "one writer, helpers only read")
        precondition(store.business.products.map(\.stage) == [.building], "an approved project is on the dashboard")
        await store.waitForSaves()
        let again = AppStore(storage: file)
        precondition(again.projects == store.projects && !again.running, "project lost on restart")
        print("PASS: project from demand to leads, question inside a step, missing seat, decision, lead with read-only helpers, restart")
    }
}
