import SwiftUI
import MyteamCore

extension LaunchMyteam {
    /// A lead splits a task, its people do it as themselves, one part is done again, and the lead sums up. Stand-in tool only.
    @MainActor static func verifyTeam(_ dir: URL) async {
        let project = dir.appendingPathComponent("team").resolvingSymlinksInPath()
        try! FileManager.default.createDirectory(at: project.appendingPathComponent(".git"), withIntermediateDirectories: true)
        let tool = dir.appendingPathComponent("team-claude"), log = dir.appendingPathComponent("team.log")
        // The shell turns "\\n" into the JSON escape for a line break.
        let script = #"""
        #!/bin/sh
        words=$(cat); id=$(uuidgen | tr A-Z a-z)
        while [ $# -gt 0 ]; do case "$1" in --resume) id=$2;; --resume=*) id=${1#--resume=};; esac; shift; done
        say() { printf '{"type":"result","subtype":"success","is_error":false,"session_id":"%s","result":"%s"}\n' "$id" "$1"; }
        note() { echo "$1" >> 'LOG'; }
        fence='```'
        case "$words" in
        *下属已交回*最后一轮*) note sum2; say '汇总：全部完成';;
        *下属已交回*) note sum1; say "返工\\n${fence}myteam-delegate\\n写文件-乙：乙返工一次\\n${fence}";;
        *'你是 Myteam 的 只读-'*|*'你是 Myteam 的 写文件-'*)
          case "$words" in *'你是 Myteam 的 写文件-乙'*) who=乙;; *'你是 Myteam 的 写文件-丙'*) who=丙;; *) who=甲;; esac
          note "start $who"; sleep 1; note "end $who"; say "${who}的结果";;
        *你的下属*) note plan; say "分工\\n${fence}myteam-delegate\\n只读-甲：甲的任务内容\\n写文件-乙：乙的任务内容\\n写文件-丙：丙的任务内容\\n${fence}";;
        *) note other; say '其他';;
        esac
        """#
        try! script.replacingOccurrences(of: "LOG", with: log.path).write(to: tool, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        func lines() -> [String] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        func until(_ done: () -> Bool) async { for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(50)) } }
        let store = DemoStore(storage: dir.appendingPathComponent("team.sqlite3"))
        store.locate = { $0 == .claude ? tool : nil }
        store.signedIn = { $0 == .claude }
        store.status = [.claude: "已登录"]
        func add(_ name: String, write: Bool = false, lead: Role? = nil) -> Role {
            var form = EmployeeForm()
            form.name = name; form.job = "负责" + name; form.directory = project.path; form.engine = .claude; form.lead = lead?.id
            if write { form.access = .workspaceWrite }
            return try! store.saveEmployee(form)
        }
        let boss = add("总管")
        let reader = add("只读-甲", lead: boss), first = add("写文件-乙", write: true, lead: boss), second = add("写文件-丙", write: true, lead: boss)
        store.draft = "@总管 做一个大任务"
        store.send()
        await until { !store.running }
        let seen = lines()
        precondition(seen.first == "plan" && seen.last == "sum2" && seen.filter { $0 == "sum1" }.count == 1, "wrong order: \(seen)")
        precondition(seen.filter { $0 == "start 乙" }.count == 2 && seen.filter { $0 == "start 甲" }.count == 1, "correction round: \(seen)")
        precondition(seen.firstIndex(of: "end 乙")! < seen.firstIndex(of: "start 丙")!, "two writers at once: \(seen)")
        for member in [reader, first, second] { precondition(store.workspace.runs.contains { $0.employeeID == member.id && $0.outcome == .completed } && store.workspace.roles[member]?.thread != nil, "not done as itself") }
        guard case .report(let who, let text, _)? = store.workspace.events.last?.kind else { fatalError("no summary") }
        precondition(who == boss && text.contains("派给了 只读-甲、写文件-乙、写文件-丙") && text.contains("汇总：全部完成"), text)
        precondition(store.squads.isEmpty && store.waiting.isEmpty)
        store.draft = "@总管 再做一个大任务"
        store.send()
        await until { lines().count >= seen.count + 2 }
        store.stop(store.workspace.roles[boss]!.current!.id, by: boss)
        await until { !store.running }
        let count = lines().count
        try? await Task.sleep(for: .milliseconds(1500))
        precondition(!store.running && lines().count == count && store.workspace.runs.last { $0.employeeID == boss.id }?.outcome == .stopped, "stopping the lead left its people working: \(store.running) \(count) \(lines().count) \(store.workspace.runs.suffix(3).map { "\($0.employee) \($0.outcome)" }) \(lines().suffix(3))")
        await store.shutdown()
        print("PASS: lead splits, people work as themselves, one writer at a time, correction, summary, stop all")
    }

    /// A task sent to the wrong member: stop it, keep the queue, hand the words over. Uses a stand-in tool, never a real AI.
    @MainActor static func verifyStops(_ dir: URL) async {
        let project = dir.appendingPathComponent("stops").resolvingSymlinksInPath()
        try! FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let tool = dir.appendingPathComponent("slow-claude"), log = dir.appendingPathComponent("slow.log")
        let reply = "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"session_id\":\"\(UUID().uuidString.lowercased())\",\"result\":\"好了\"}"
        try! """
        #!/bin/sh
        words=$(cat)
        case "$words" in *排队任务二*) ;; *慢任务*) echo start >> '\(log.path)'; sleep 4; echo ended >> '\(log.path)';; esac
        echo '\(reply)'
        """.write(to: tool, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        func lines() -> [Substring] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n") }
        func until(_ done: () -> Bool) async { for _ in 0..<160 where !done() { try? await Task.sleep(for: .milliseconds(50)) } }
        let store = DemoStore(storage: dir.appendingPathComponent("stops.sqlite3"))
        store.locate = { $0 == .claude ? tool : nil }
        store.signedIn = { $0 == .claude }
        store.status = [.claude: "已登录"]
        func add(_ name: String) -> Role {
            var form = EmployeeForm()
            form.name = name; form.job = "负责" + name; form.directory = project.path; form.engine = .claude
            return try! store.saveEmployee(form)
        }
        let wrong = add("小错"), right = add("小对")
        func send(_ text: String) -> UUID {
            store.draft = text
            store.send()
            guard let id = store.workspace.events.last?.runs?.first else { fatalError("not sent: \(text) \(store.plan == nil) \(store.warning ?? "")") }
            return id
        }
        let first = send("@小错 慢任务一")
        await until { lines().count == 1 }
        precondition(lines() == ["start"], "the stand-in did not start")
        let second = send("@小错 排队任务二"), third = send("@小错 排队任务三")
        store.stop(third, by: wrong)
        await until { store.workspace.progress(of: third, by: wrong) == nil }
        precondition(store.workspace.progress(of: first, by: wrong) == .running && store.workspace.progress(of: second, by: wrong) == .queued, "taking one back touched another")
        store.draft = "没写完的草稿"
        guard case .dispatch(let tasks)? = store.workspace.events.first(where: { $0.runs == [first] })?.kind else { fatalError("no dispatch") }
        store.reassign(tasks[0], run: first, to: right)
        await until { lines().count == 2 && store.workspace.progress(of: second, by: wrong) == nil }
        let halted = store.workspace.runs.first { $0.id == first }
        precondition(halted?.outcome == .stopped, "the wrong one was not stopped")
        precondition(store.workspace.runs.contains { $0.id == second && $0.outcome == .completed }, "the queue was lost")
        precondition(store.workspace.roles[right]?.current?.assignment.instruction == "慢任务一" && store.draft == "没写完的草稿", "the words did not move: \(lines()) \(store.workspace.roles[right]?.current?.assignment.instruction ?? "-") draft \(store.draft) plan \(store.plan != nil) \(store.warning ?? "") \(store.workspace.roles[right]?.history ?? [])")
        await until { !store.running }
        precondition(lines() == ["start", "start", "ended"], "the stopped tool kept running: \(lines())")
        precondition(store.workspace.runs.last { $0.employeeID == right.id }?.outcome == .completed && store.stopping.isEmpty)
        precondition(!store.workspace.runs.contains { $0.id == third }, "a withdrawn task ran")
        await store.shutdown()
        print("PASS: stop one task, keep the queue, take back, hand over")
    }
}
