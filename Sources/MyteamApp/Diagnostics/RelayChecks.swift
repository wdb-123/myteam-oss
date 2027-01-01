import SwiftUI
import MyteamCore

extension LaunchMyteam {
    /// The whole relay through the real store, with shell scripts in place of the CLIs.
    @MainActor static func verifyRelay(_ dir: URL) async {
        let project = dir.appendingPathComponent("relay").resolvingSymlinksInPath()
        try! FileManager.default.createDirectory(at:project,withIntermediateDirectories:true)
        func script(_ name: String, _ body: String) -> URL {
            let url = dir.appendingPathComponent(name)
            try! ("#!/bin/sh\ncat > '\(dir.path)/\(name).prompt'\necho run >> '\(dir.path)/\(name).count'\n" + body).write(to:url,atomically:true,encoding:.utf8)
            try! FileManager.default.setAttributes([.posixPermissions:0o755],ofItemAtPath:url.path)
            return url
        }
        func prompt(_ name: String) -> String { (try? String(contentsOf:dir.appendingPathComponent(name + ".prompt"),encoding:.utf8)) ?? "" }
        func count(_ name: String) -> Int {
            ((try? String(contentsOf:dir.appendingPathComponent(name + ".count"),encoding:.utf8)) ?? "").split(separator:"\n").count
        }
        let empty = #"echo '{"type":"turn.failed","error":{"message":"You have hit your usage limit: usage limit reached"}}'; exit 1"#
        let session = UUID().uuidString.lowercased()
        let ask = #"页面完成\n\n```myteam-ask\n问题：现在发布吗？\n选项：发布\n选项：先不发\n```"#
        let codex = script("codex",empty)
        let claude = script("claude","cat <<'END'\n{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"session_id\":\"\(session)\",\"result\":\"\(ask)\"}\nEND\n")
        // Retry a pinned, offline provider without replaying the draft or changing the employee.
        do {
            let desk = AppStore(storage: dir.appendingPathComponent("offline-retry.sqlite3"))
            var member = EmployeeForm()
            member.name = "产品测试"
            member.job = "产品调研"
            member.directory = project.path
            member.engine = .codex
            let owner = try! desk.saveEmployee(member)
            desk.locate = { $0 == .claude ? claude : nil }
            desk.signedIn = { $0 == .claude }
            desk.status = [.codex: "未登录", .claude: "未登录"]
            let pinned = ModelChoice(engine: .codex, id: "missing")
            let stopped = try! desk.commit { state in
                let run = state.projects.submit("继续离线交接测试", to: owner, choice: pinned)[0]
                state.projects.stop(run, reason: "网络未就绪")
                return run.id
            }
            desk.draft = "保持草稿"
            desk.retryReply(stopped, role: owner)
            guard let retry = desk.plan, let rerouted = retry.selecting(.claude) else { fatalError("offline retry is stuck") }
            desk.status[.claude] = "已登录"
            desk.leftOut = [owner.id: [79]]
            desk.plan = rerouted
            precondition(desk.leftOut[owner.id] == [79] && desk.availableEngine(for: rerouted.assignments[0]) == .claude)
            desk.confirm(retry)
            precondition(!desk.running && desk.plan != nil)
            desk.confirm(rerouted)
            for _ in 0..<200 where desk.running { try? await Task.sleep(for: .milliseconds(50)) }
            precondition(desk.workspace.runs.last?.outcome == .completed && desk.workspace.runs.last?.engine == .claude)
            precondition(desk.workspace.roles[owner]?.engine == .codex && desk.draft == "保持草稿")
            precondition(desk.workspace.retryTask(stopped, for: owner) == nil && count("claude") == 1)
            var form = desk.form(for: owner)
            form.backups = [BackupEngine(engine: .claude, write: true)]
            try! desk.saveEmployee(form)
            desk.status[.codex] = "网络未就绪"
            let (_, runs) = try! desk.remoteDispatch("手机离线接手", to: owner.id)
            for _ in 0..<200 where desk.running { try? await Task.sleep(for: .milliseconds(50)) }
            precondition(desk.workspace.outcome(of: runs[0].id)?.contains("页面完成") == true && count("claude") == 2)
            precondition(desk.workspace.roles[owner]?.engine == .codex)
            var peer = EmployeeForm()
            peer.name = "CTO-测试"
            peer.job = "研发"
            peer.directory = project.path
            let cto = try! desk.saveEmployee(peer)
            try! desk.commit { state in
                let source = state.projects.submit("国内这个市场有多少？", to: cto)[0]
                state.projects.finish(source, summary: "光学测量市场的区分标记 market-217", on: .codex)
                let other = state.projects.submit("团队下周安排", to: cto)[0]
                state.projects.finish(other, summary: "unrelated-402", on: .codex)
            }
            let request = "看看我跟 CTO 的对话，看看光学测量市场有多大？"
            let inquiry = Assignment(role: owner, instruction: request)
            let excerpt = desk.workspace.namedConversation(for: inquiry, business: desk.business)
            precondition(excerpt?.contains("market-217") == true && excerpt?.contains("unrelated-402") == false)
            var hidden = desk.business
            hidden.setLevel(.none, .talks, for: owner.duty)
            precondition(desk.workspace.namedConversation(for: inquiry, business: hidden) == nil)
            precondition(desk.workspace.namedConversation(for: Assignment(role: owner, instruction: "不要查看我跟 CTO 的对话"), business: desk.business) == nil)
            _ = try! desk.remoteDispatch(request, to: owner.id)
            for _ in 0..<200 where desk.running { try? await Task.sleep(for: .milliseconds(50)) }
            precondition(prompt("claude").contains("market-217") && !prompt("claude").contains("unrelated-402"))
            // A tool that fails for any reason of its own hands the task on, also when the owner picked it for this message.
            let down = script("codex-down", #"echo '{"type":"turn.failed","error":{"message":"stream error: network unreachable"}}'; exit 1"#)
            desk.locate = { $0 == .codex ? down : $0 == .claude ? claude : nil }
            desk.status = [.codex: "已登录", .claude: "已登录"]
            func deliver(_ text: String, _ choice: ModelChoice?) async {
                let before = desk.workspace.runs.count
                desk.filterGroup(owner)
                desk.chooseModel(choice)
                desk.draft = text
                desk.send()
                for _ in 0..<400 where desk.running || desk.workspace.runs.count == before { try? await Task.sleep(for: .milliseconds(50)) }
            }
            await deliver("把首页文案改短", ModelChoice(engine: .codex))
            precondition(count("codex-down") == 1 && desk.workspace.runs.last?.engine == .claude && desk.workspace.runs.last?.outcome == .completed, "picked tool failed: \(String(describing: desk.workspace.runs.last))")
            precondition(prompt("claude").contains("由你接着做完") && prompt("claude").contains("已经完成的不要重做"), "the next tool checks before repeating")
            precondition(desk.workspace.roles[owner]?.engine == .codex && desk.runCoordinator.isUnwell(.codex))
            await deliver("再改短一点", nil)
            precondition(count("codex-down") == 1 && desk.workspace.runs.last?.outcome == .completed, "a tool that just failed is not tried first again")
            // A plugin's skill goes along with the task that names it, and with no other.
            do {
                try await desk.pluginHost.review(PluginPackageChecks.sample)
                try desk.pluginHost.install()
            } catch { fatalError("sample plugin: \(error.localizedDescription)") }
            await deliver("/quick-notes:tidy 牛奶 skill-318", nil)
            precondition(desk.workspace.runs.last?.outcome == .completed && prompt("claude").contains("## 插件技能")
                         && prompt("claude").contains("要整理的内容：牛奶 skill-318"), "a called skill reaches the tool")
            await deliver("标题再短一点", nil)
            precondition(!prompt("claude").contains("插件技能"), "a skill is not kept for later tasks")
            let lost = script("claude-down", "exit 1")
            desk.locate = { $0 == .codex ? down : $0 == .claude ? lost : nil }
            await deliver("换个标题", ModelChoice(engine: .codex))
            precondition(desk.workspace.runs.last?.outcome == .stopped && count("claude-down") == 1, "each tool gets one try")
            desk.chooseModel(nil)
            await desk.shutdown()
            try! FileManager.default.removeItem(at: dir.appendingPathComponent("claude.count"))
            print("PASS: offline retry, manual one-off switch, stale sheet, phone backup without primary CLI")
        }
        let store = AppStore(storage:dir.appendingPathComponent("relay.sqlite3"))
        store.locate = { $0 == .codex ? codex : $0 == .claude ? claude : nil }
        store.signedIn = { $0 == .claude }
        store.status = [.codex:"已登录",.claude:"已登录"]
        var form = EmployeeForm()
        form.name = "阿墨"
        form.job = "开发"
        form.directory = project.path
        form.access = .workspaceWrite
        func settle() async { for _ in 0..<200 where store.running { try? await Task.sleep(for:.milliseconds(50)) } }
        let dev = try! store.saveEmployee(form)
        precondition(store.aiSummary.text == "2 个 AI 可用")
        store.filterGroup(dev)
        store.draft = "做登录页"
        store.send()
        await settle()
        precondition(store.workspace.runs.last?.engine == .claude && store.workspace.runs.last?.outcome == .completed && count("claude") == 1,
                     "a tool out of quota hands over without any setup")
        precondition(prompt("claude").contains(DeviceRequest.guidance))
        form = store.form(for:dev)
        form.backups = [BackupEngine(engine:.cursor,write:true),BackupEngine(engine:.claude,write:true)]
        try! store.saveEmployee(form)
        store.draft = "登录页加上找回密码"
        store.send()
        await settle()
        precondition(store.workspace.runs.last?.engine == .claude && store.workspace.runs.last?.outcome == .completed, "stand-in did not finish")
        precondition(prompt("claude").contains("对话交接") && prompt("claude").contains("从中断处继续"), "conversation missing")
        precondition(store.workspace.roles[dev]?.engine == .codex && store.workspace.roles[dev]?.access == .workspaceWrite)
        precondition(store.health(.codex) == .empty && store.aiSummary.text == "Codex 额度用完", store.aiSummary.text)
        store.status[.codex] = "未登录"
        precondition(store.aiSummary.text == "Codex 需要登录")
        store.status[.codex] = "已登录"
        // The daily brief hands out its task without touching the draft or the chosen recipient.
        var sales = EmployeeForm()
        sales.name = "销售-皮卡丘"
        sales.job = "寻找客户并成交"
        sales.directory = project.path
        sales.engine = .claude
        let seller = try! store.saveEmployee(sales)
        precondition(store.focus?.id == "accounts")
        store.skip(store.focus!)
        var prospect = Customer()
        prospect.name = "回归客户"
        prospect.next = "对齐试用范围"
        try! store.saveCustomer(prospect)
        let focus = store.focus!
        precondition(focus.id.hasPrefix("customer-") && focus.title.contains(prospect.next) && !store.assigned(focus))
        store.draft = "我的草稿"
        store.navigate(to: .books)
        store.accept(focus)
        await settle()
        precondition(store.assigned(focus) && store.page == .books && store.draft == "我的草稿" && store.groupFilter == dev, "focus disturbed the composer")
        precondition(store.workspace.runs.last?.employeeID == seller.id && prompt("claude").contains("先不要联系客户"), "focus not delivered")
        precondition(!prompt("claude").contains(DeviceRequest.guidance))
        store.workspace.openDecisions.filter { $0.employeeID == seller.id }.forEach(store.dismiss)
        await store.waitForSaves()
        let rechecked = AppStore(storage:dir.appendingPathComponent("relay.sqlite3"))
        precondition(rechecked.focus?.id != focus.id && rechecked.assigned(focus), "focus state lost")
        // Looking something up stays in the same chat, starts nobody and keeps the next message a task if asked.
        store.searchHome = dir.appendingPathComponent("no-transcripts")
        store.filterGroup(nil)
        store.draft = "之前登录页怎么说的？"
        precondition(store.isLookup(store.draft))
        let runs = store.workspace.runs.count
        store.send()
        precondition(store.searching != nil && store.draft.isEmpty && !store.running)
        for _ in 0..<100 where store.searching != nil { try? await Task.sleep(for:.milliseconds(20)) }
        precondition(store.workspace.events.last?.hits?.contains { $0.text.contains("登录页") } == true && store.workspace.runs.count == runs, "lookup")
        store.reconsider("之前登录页怎么说的？")
        precondition(!store.isLookup(store.draft), "the user decides what is a task")
        store.draft = "没写完的草稿"
        store.mention(dev)
        precondition(store.groupFilter == nil && store.draft == "@阿墨 没写完的草稿" && store.page == .desk, "mention keeps the whole chat")
        store.draft = "没写完的草稿"
        let before = count("claude")
        let decision = store.workspace.openDecisions.first!
        store.draft = "没写完的草稿"
        let attempts = count("codex")
        precondition(store.answer(decision,with:"先不发"))
        await settle()
        precondition(store.draft == "没写完的草稿" && prompt("claude").contains("我的决定：先不发"), "answer lost")
        precondition(count("codex") == attempts && count("claude") == before + 1, "known-empty account must be skipped")
        // Quota is back: a fresh launch returns to the preferred tool and catches it up.
        let reply = "while [ $# -gt 0 ]; do [ \"$1\" = --output-last-message ] && printf 已发布 > \"$2\"; shift; done\necho '{\"type\":\"thread.started\",\"thread_id\":\"\(UUID().uuidString)\"}'\n"
        _ = script("codex",reply)
        await store.waitForSaves()
        let reopened = AppStore(storage:dir.appendingPathComponent("relay.sqlite3"))
        reopened.locate = store.locate
        reopened.signedIn = store.signedIn
        reopened.status = store.status
        reopened.filterGroup(dev)
        reopened.draft = "现在发布"
        reopened.send()
        for _ in 0..<200 where reopened.running { try? await Task.sleep(for:.milliseconds(50)) }
        precondition(reopened.workspace.runs.last?.engine == .codex && reopened.workspace.runs.last?.outcome == .completed, "did not return to the preferred tool")
        precondition(prompt("codex").contains("页面完成") && prompt("codex").contains("先不发"), "returning tool missed the conversation")
        let prior = reopened.business.memoryRuns?.count ?? 0
        reopened.draft = "继续"
        reopened.send()
        for _ in 0..<200 where reopened.running { try? await Task.sleep(for:.milliseconds(50)) }
        let follow = prompt("codex")
        precondition(!follow.contains("相关会话说明") && !follow.contains("部门共享会话库") && !follow.contains("仍然有效的进度"))
        precondition(reopened.business.memoryRuns?.count == prior + 1 && reopened.business.memoryReport(members: [dev]).joined().contains(dev.title))
        // Public research: nothing leaves before approval, and an empty result leaves the question open.
        final class Log: @unchecked Sendable { var asked = 0; var reply = #"{"hits":[]}"# }
        let log = Log()
        reopened.publicFetch = { _ in log.asked += 1; return (Data(log.reply.utf8), 200) }
        let block = #"先查证据\n\n```myteam-collect\n来源：Hacker News\n关键词：would pay\n```"#
        _ = script("claude","cat <<'END'\n{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"session_id\":\"\(session)\",\"result\":\"\(block)\"}\nEND\n")
        var product = EmployeeForm()
        product.name = "产品经理"
        product.job = "挖掘客户需求"
        product.directory = project.path
        product.engine = .claude
        let owner = try! reopened.saveEmployee(product)
        reopened.filterGroup(owner)
        reopened.draft = "调研付费意愿"
        reopened.send()
        for _ in 0..<200 where reopened.running { try? await Task.sleep(for:.milliseconds(50)) }
        precondition(prompt("claude").contains("当前可用的来源：Hacker News、GitHub，") && !prompt("claude").contains("{来源}"), "source names")
        let question = reopened.workspace.openDecisions.first { $0.employeeID == owner.id }!
        precondition(CollectRequest(question:question.question) != nil && log.asked == 0, "searched before approval")
        // The question is answered in the chat, so the rail does not repeat it and the bell jumps there.
        let bell = reopened.attentionEvents.first { if case .question(let item, _) = $0 { item.id == question.id } else { false } }!
        precondition(!reopened.railEvents.contains { $0.id == bell.id }, "question shown twice")
        reopened.openChat(nil)
        reopened.classicRails.rightCollapsed = true
        reopened.navigate(to: .projects)
        reopened.revealNotification(bell.id)
        precondition(reopened.onDesk && reopened.groupFilter == owner && reopened.classicRails.rightCollapsed
                     && reopened.classicRails.askTarget == question.id && reopened.unreadTarget == reopened.workspace.asking(question)?.id, "jump to question")
        reopened.openToday()
        precondition(!reopened.classicRails.rightCollapsed, "today opens the rail")
        reopened.classicRails.rightCollapsed = true
        (reopened.classicRails.askTarget, reopened.unreadTarget) = (nil, nil)
        precondition(reopened.answer(question,with:CollectRequest.approve))
        for _ in 0..<100 where reopened.collecting.contains(question.id) { try? await Task.sleep(for:.milliseconds(20)) }
        precondition(log.asked == 1 && reopened.warning != nil && reopened.workspace.openDecisions.contains { $0.id == question.id }, "empty result must stay open")
        log.reply = #"{"hits":[{"objectID":"42","created_at":"2026-04-02T10:00:00Z","comment_text":"I would happily pay","story_title":"Agents"}]}"#
        precondition(reopened.answer(question,with:CollectRequest.approve))
        for _ in 0..<100 where reopened.collecting.contains(question.id) { try? await Task.sleep(for:.milliseconds(20)) }
        for _ in 0..<200 where reopened.running { try? await Task.sleep(for:.milliseconds(50)) }
        precondition(log.asked == 2 && prompt("claude").contains("I would happily pay") && !reopened.workspace.openDecisions.contains { $0.id == question.id }, "findings not delivered")
        reopened.workspace.openDecisions.filter { $0.employeeID == owner.id }.forEach(reopened.dismiss)
        // The look is a choice about the window: nothing in the team changes, and checks never write the user's preference.
        let kept = UserDefaults.standard.object(forKey: "classicLook") as? Bool
        let (messages, page) = (reopened.workspace.events.count, reopened.page)
        reopened.draft = "换风格时的草稿"
        reopened.classic.toggle()
        precondition(reopened.classic && reopened.draft == "换风格时的草稿" && reopened.page == page && reopened.workspace.events.count == messages)
        reopened.classic.toggle()
        precondition(!reopened.classic && UserDefaults.standard.object(forKey: "classicLook") as? Bool == kept, "look")
        reopened.draft = ""
        // HR delivers a profile, one approval creates the member.
        let file = #"理由\n\n```myteam-hire\n姓名：市场总监-妙蛙\n职能：市场\n岗位职责：制定市场策略\n关键词：市场策略\n头像：喷火龙\nAI：Claude Code\n备用：无\n权限：只读\n配置文件：\n# 身份\n你是市场总监。\n```"#
        _ = script("claude","cat <<'END'\n{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"session_id\":\"\(session)\",\"result\":\"\(file)\"}\nEND\n")
        var hr = EmployeeForm()
        (hr.name, hr.job, hr.directory, hr.engine) = ("HR-大黄", "帮我招人", project.path, .claude)
        let recruiter = try! reopened.saveEmployee(hr)
        reopened.filterGroup(recruiter)
        reopened.draft = "帮我招聘一个市场总监"
        reopened.send()
        for _ in 0..<200 where reopened.running { try? await Task.sleep(for:.milliseconds(50)) }
        precondition(prompt("claude").contains("（HR，头像机器人1）") && !prompt("claude").contains("{成员}"), "HR knows the team")
        let waiting = reopened.workspace.openDecisions.first { $0.employeeID == recruiter.id }!
        let staff = reopened.workspace.employees.count
        // "同意" in the chat is not the approval; the card is. The words stay in the composer.
        reopened.filterGroup(nil)
        reopened.draft = "同意"
        reopened.send()
        precondition(!reopened.running && reopened.draft == "同意" && reopened.warning?.contains("卡片") == true && reopened.workspace.employees.count == staff, "typed consent")
        (reopened.draft, reopened.warning) = ("", nil)
        precondition(reopened.hire(HireRequest(question:waiting.question)!.form(directory:waiting.project), for:waiting))
        precondition(!reopened.hire(HireRequest(question:waiting.question)!.form(directory:waiting.project), for:waiting) && !reopened.running, "approved once, nothing sent")
        reopened.warning = nil
        let newcomer = reopened.workspace.employees.first { $0.title == "市场总监-妙蛙" }!
        precondition(reopened.workspace.employees.count == staff + 1 && reopened.form(for:newcomer).handbook.contains("你是市场总监"))
        reopened.filterGroup(newcomer)
        reopened.draft = "定一个主渠道"
        reopened.send()
        for _ in 0..<200 where reopened.running { try? await Task.sleep(for:.milliseconds(50)) }
        precondition(prompt("claude").contains("【你的配置文件") && prompt("claude").contains("你是市场总监。"), "every task carries the member's file")
        print("PASS: HR profile, one approval, member at work")
        // A method written in the chat is in the next prompt after one approval, and gone when switched off.
        let method = #"好了\n\n```myteam-skill\n名称：渠道打分\n岗位：市场\n用途：给渠道打分\n作用：分析资料\n触发词：渠道打分\n需要资料：无\n示例任务：渠道打分：\n工作方法：\n1. 按成本和转化各打 5 分。\n```"#
        _ = script("claude","cat <<'END'\n{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"session_id\":\"\(session)\",\"result\":\"\(method)\"}\nEND\n")
        func tell(_ text: String) async {
            reopened.draft = text
            reopened.send()
            for _ in 0..<200 where reopened.running { try? await Task.sleep(for:.milliseconds(50)) }
        }
        await tell("给自己加一个渠道打分的能力")
        precondition(prompt("claude").contains("myteam-skill") && prompt("claude").contains("报价和交期对比（采购）") && !prompt("claude").contains("{能力}"), "the writer knows the format and what exists")
        let offered = reopened.workspace.openDecisions.last { $0.employeeID == newcomer.id }!
        precondition(reopened.approveSkill(offered) && !reopened.approveSkill(offered) && !reopened.running)
        reopened.warning = nil
        let pending = reopened.workspace.openDecisions.count
        await tell("渠道打分：公众号和小红书")
        precondition(reopened.workspace.openDecisions.count > pending, "offers a card again")
        let card = reopened.workspace.openDecisions.last { $0.employeeID == newcomer.id }!
        precondition(prompt("claude").contains("按成本和转化各打 5 分"), "in use at once")
        precondition(reopened.useSkill(nil, of: reopened.shelf.modules[0]))
        _ = script("claude","cat <<'END'\n{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"session_id\":\"\(session)\",\"result\":\"好\"}\nEND\n")
        await tell("渠道打分：再看知乎")
        precondition(reopened.workspace.openDecisions.contains { $0.id == card.id }, "a new task leaves the card open")
        precondition(!prompt("claude").contains("按成本和转化各打 5 分"), "switched off")
        reopened.workspace.openDecisions.filter { $0.employeeID == newcomer.id }.forEach(reopened.dismiss)
        // An answer typed without a name reaches whoever asked, and closes the question.
        let asks = #"先定一件事。\n\n```myteam-ask\n问题：先做公众号还是小红书？\n选项A：公众号\n选项B：小红书\n```"#
        _ = script("claude","cat <<'END'\n{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"session_id\":\"\(session)\",\"result\":\"\(asks)\"}\nEND\n")
        await tell("先做哪个渠道")
        reopened.filterGroup(nil)
        let open = reopened.workspace.openDecisions.last { $0.employeeID == newcomer.id }!
        _ = script("claude","cat <<'END'\n{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"session_id\":\"\(session)\",\"result\":\"好\"}\nEND\n")
        await tell("公众号吧，里面有很多开发和数据库的内容")
        precondition(reopened.draft.isEmpty && !reopened.workspace.openDecisions.contains { $0.id == open.id }, "typed answer")
        precondition(prompt("claude").contains("先做公众号还是小红书") && prompt("claude").contains("公众号吧，里面有很多"), "the question goes along")
        print("PASS: method from the chat, one approval, in use without a restart")
        print("PASS: public research only after approval")
        print("PASS: quota relay, consent, handoff, decision answer, return to preferred tool")
    }
}
