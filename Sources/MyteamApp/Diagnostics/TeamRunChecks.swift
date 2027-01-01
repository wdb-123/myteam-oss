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
        say() { printf '{"type":"result","subtype":"success","is_error":false,"session_id":"%s","result":"%s","usage":{"input_tokens":3,"cache_creation_input_tokens":4,"cache_read_input_tokens":5,"output_tokens":2}}\n' "$id" "$1"; }
        note() { echo "$1" >> 'LOG'; }
        fence='```'
        case "$words" in
        *手机接力验证*myteam-handoff*) say "${fence}myteam-handoff\\ncodex\\n继续远程作业 job-73\\n${fence}";;
        *同事已交回*最后一轮*) note sum2; say '汇总：全部完成';;
        *同事已交回*) note sum1; say "返工\\n${fence}myteam-delegate\\n写文件-乙：乙返工一次\\n${fence}";;
        *'你是 Myteam 的 只读-'*|*'你是 Myteam 的 写文件-'*)
          case "$words" in *'你是 Myteam 的 写文件-乙'*) who=乙;; *'你是 Myteam 的 写文件-丙'*) who=丙;; *) who=甲;; esac
          note "start $who"; sleep 1; note "end $who"; say "${who}的结果";;
        *可协作员工*) note plan; say "分工\\n${fence}myteam-delegate\\n只读-甲：甲的任务内容\\n写文件-乙：乙的任务内容\\n写文件-丙：丙的任务内容\\n${fence}";;
        *) note other; say '其他';;
        esac
        """#
        try! script.replacingOccurrences(of: "LOG", with: log.path).write(to: tool, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        func lines() -> [String] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }
        func until(_ done: () -> Bool) async { for _ in 0..<400 where !done() { try? await Task.sleep(for: .milliseconds(50)) } }
        let store = AppStore(storage: dir.appendingPathComponent("team.sqlite3"))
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
        let calls = store.tokenBook.rows
        precondition(calls.count == 7 && calls.allSatisfy { $0.usage?.total == 14 })
        precondition(calls.filter { $0.employee == boss.id }.count == 3 && calls.filter { $0.employee == first.id }.count == 2)
        store.draft = "@总管 再做一个大任务"
        store.send()
        await until { lines().count >= seen.count + 2 }
        store.stop(store.workspace.roles[boss]!.current!.id, by: boss)
        await until { !store.running }
        let count = lines().count
        try? await Task.sleep(for: .milliseconds(1500))
        precondition(!store.running && lines().count == count && store.workspace.runs.last { $0.employeeID == boss.id }?.outcome == .stopped, "stopping the lead left its people working: \(store.running) \(count) \(lines().count) \(store.workspace.runs.suffix(3).map { "\($0.employee) \($0.outcome)" }) \(lines().suffix(3))")
        let codex = dir.appendingPathComponent("relay-codex")
        try! """
        #!/bin/sh
        case "$(cat)" in *job-73*手机接力验证*) ;; *) exit 1;; esac
        while [ "$#" -gt 0 ]; do
            if [ "$1" = --output-last-message ]; then echo '接手完成' > "$2"; fi
            shift
        done
        echo '{"type":"thread.started","thread_id":"\(UUID().uuidString)"}'
        echo '{"type":"turn.completed","usage":{"input_tokens":25,"cached_input_tokens":11,"output_tokens":3}}'
        """.write(to: codex, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: codex.path)
        store.locate = { $0 == .codex ? codex : tool }
        store.status[.codex] = "已登录"
        let (_, runs) = try! store.remoteDispatch("手机接力验证", to: first.id)
        await until { !store.running }
        precondition(store.workspace.outcome(of: runs[0].id)?.contains("接手完成") == true &&
                     store.workspace.roles[first]?.engine == .claude, "phone relay lost task, progress or default engine")
        let relay = store.tokenBook.receipts(runs[0].id)
        precondition(relay.map(\.engine) == [.claude,.codex] && TokenSummary(relay).total == 42,
                     "both attempts belong to one report")
        await store.shutdown()
        print("PASS: lead splits, people work as themselves, one writer at a time, correction, summary, stop all")
    }

    /// Words sent while a member works, through the real dispatch path with a stand-in Claude Code that reads stdin:
    /// delivered into the running turn, a quick burst made one task, and 插话并改方向 continuing the same session.
    @MainActor static func verifyFollowups(_ dir: URL) async {
        let project = dir.appendingPathComponent("followups").resolvingSymlinksInPath()
        try! FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let tool = dir.appendingPathComponent("live-claude"), log = dir.appendingPathComponent("live.log")
        try! #"""
        #!/usr/bin/python3 -I
        import json, queue, sys, threading, time, uuid
        args = sys.argv[1:]
        sid = args[args.index("--resume") + 1] if "--resume" in args else str(uuid.uuid4())
        q = queue.Queue()
        def pump():
            for line in sys.stdin: q.put(line)
            q.put(None)
        threading.Thread(target=pump, daemon=True).start()
        def text(line):
            c = json.loads(line)["message"]["content"]
            return c if isinstance(c, str) else "".join(b.get("text", "") for b in c)
        def say(o): print(json.dumps(o, ensure_ascii=False), flush=True)
        say({"type": "system", "subtype": "init", "session_id": sid})
        first = q.get(); task = text(first)
        with open(LOG, "a") as f: f.write(json.dumps({"resume": "--resume" in args, "sid": sid, "task": task}, ensure_ascii=False) + "\n")
        print(first.strip(), flush=True)
        heard, end = [], time.time() + (6 if "慢" in task else 0.5)
        while time.time() < end:
            try: line = q.get(timeout=0.1)
            except queue.Empty: continue
            if line is None: break
            print(line.strip(), flush=True); heard.append(text(line))
            if "插话" in text(line): say({"type": "assistant", "message": {"content": [{"type": "text", "text": "【回复插话】收到，按这个改。\n\n接着查。"}]}})
        say({"type": "result", "subtype": "success", "is_error": False, "session_id": sid, "result": "完成" + "".join("｜" + h for h in heard)})
        while q.get() is not None: pass
        """#.replacingOccurrences(of: "LOG", with: "'\(log.path)'").write(to: tool, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        struct Line: Decodable { let resume: Bool; let sid: String; let task: String }
        func lines() -> [Line] {
            ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").compactMap { try? JSONDecoder().decode(Line.self, from: Data($0.utf8)) }
        }
        func until(_ done: () -> Bool) async { for _ in 0..<300 where !done() { try? await Task.sleep(for: .milliseconds(50)) } }
        let store = AppStore(storage: dir.appendingPathComponent("followups.sqlite3"))
        store.locate = { $0 == .claude ? tool : nil }
        store.signedIn = { $0 == .claude }
        store.status = [.claude: "已登录"]
        func add(_ name: String) -> Role {
            var form = EmployeeForm()
            form.name = name; form.job = "负责" + name; form.directory = project.path; form.engine = .claude
            return try! store.saveEmployee(form)
        }
        let geng = add("小耿"), fresh = add("小新")
        func send(_ text: String) {
            store.draft = text
            store.send()
            precondition(store.draft.isEmpty, "not sent: \(text) \(store.warning ?? "")")
        }

        // The member's answer to mid-task words is its first paragraph after the marker.
        precondition(LiveInput.answer(in: "【回复插话】：用的是 ggnp。\n\n继续部署。").map { "\($0.answer)|\($0.rest)" } == "用的是 ggnp。|继续部署。"
                     && LiveInput.answer(in: "先看日志") == nil && LiveInput.answer(in: "【回复插话】") == nil, "interjection answer split")

        // 1. Delivered into the running turn: nothing queues, one run answers both.
        send("@小耿 慢任务一")
        await until { store.runCoordinator.inputs[geng]?.isOpen == true }
        precondition(store.runCoordinator.inputs[geng]?.isOpen == true, "live input never opened")
        send("@小耿 实际插好了，是松吸策略拦住了")
        let word = store.workspace.events.last!.id
        await until { store.workspace.delivered(word, to: geng) }
        precondition(store.workspace.delivered(word, to: geng) && store.workspace.bundle(of: geng) == nil && store.workspace.roles[geng]?.pending.isEmpty == true,
                     "the words did not reach the running task: \(store.workspace.roles[geng]?.pending.map(\.assignment.instruction) ?? [])")
        await until { !store.running }
        precondition(lines().count == 1, "a second turn ran: \(lines().map(\.task))")
        guard case .report(_, let answer, _)? = store.workspace.events.last(where: { $0.run != nil })?.kind else { fatalError("no reply") }
        precondition(answer.contains("松吸策略拦住了"), "the answer missed the words: \(answer)")
        // As in Claude Code, the words get their own reply under them, and the task still ends with its result.
        let said = store.workspace.events.firstIndex { if case .report(let who, "收到，按这个改。", _) = $0.kind { who == geng && $0.run == nil } else { false } }
        let asked = store.workspace.events.firstIndex { $0.id == word }
        let finished = store.workspace.events.lastIndex { $0.run != nil }
        precondition(said != nil && asked! < said! && said! < finished!, "the mid-task words got no reply of their own: \(String(describing: said)) \(String(describing: asked)) \(String(describing: finished)) \(store.workspace.events.suffix(6).map { e -> String in switch e.kind { case .report(_, let t, _): "R[\(e.run == nil ? "-" : "run")]" + String(t.prefix(30)); case .user(let t): "U" + t; case .dispatch: "D"; case .clarify(let t): "C" + t } })")
        precondition(store.runCoordinator.steps[geng]?.contains { $0.text.contains("回复插话") } != true, "the answer stayed in the progress")

        // 1b. The phone adds to a running task: accepted, not reported as a failure, and read by the running turn.
        send("@小耿 慢任务三")
        await until { store.runCoordinator.inputs[geng]?.isOpen == true }
        let (_, phoned) = try! store.remoteDispatch("手机补充：是右臂", to: geng.id)
        let phoneWord = store.workspace.events.last!.id
        precondition(phoned.isEmpty, "the phone's words became another task")
        await until { store.workspace.delivered(phoneWord, to: geng) }
        precondition(store.workspace.delivered(phoneWord, to: geng), "the phone's words did not reach the running task")
        await until { !store.running }
        precondition(lines().count == 2, "a second turn ran for the phone's words: \(lines().map(\.task))")

        // 2. A quick burst while the owner keeps typing becomes one task.
        send("@小耿 第一句")
        store.draft = "@小耿 第二"
        try? await Task.sleep(for: .milliseconds(400))
        precondition(store.runCoordinator.held.contains(geng) && lines().count == 2, "the first message launched while the owner was typing")
        send("@小耿 第二句")
        await until { !store.running }
        precondition(lines().count == 3 && lines().last!.task.contains("第一句\n\n第二句"), "the burst was not one task: \(lines().map(\.task))")
        let burst = store.workspace.runs.filter { $0.employeeID == geng.id }
        precondition(burst.count == 3 && burst.last?.instruction == "第一句\n\n第二句", "burst runs: \(burst.map(\.instruction))")

        // 2b. Sent, then the rest a second later without typing in between (the phone, a paste): still one task.
        send("@小耿 说错了")
        try? await Task.sleep(for: .milliseconds(1000))
        precondition(lines().count == 3, "the first line launched before the owner could add to it")
        send("@小耿 是左臂")
        await until { !store.running }
        precondition(lines().count == 4 && lines().last!.task.contains("说错了\n\n是左臂"), "a quick follow-up was not one task: \(lines().map(\.task))")

        // 3. 插话并改方向 on a member with no session yet: stop, keep the session the tool opened, restart at once.
        send("@小新 慢任务二")
        await until { store.runCoordinator.session(of: fresh) != nil && lines().count == 5 }
        guard let running = store.workspace.roles[fresh]?.current, let session = store.runCoordinator.session(of: fresh) else { fatalError("no session") }
        precondition(store.workspace.roles[fresh]?.thread == nil, "already had a session")
        store.redirect(running.id, by: fresh, text: "改查松吸策略")
        await until { lines().count == 6 }
        await until { !store.running }
        let tries = lines()
        precondition(tries.count == 6 && tries[5].resume && tries[5].sid.lowercased() == session.uuidString.lowercased(), "the restart did not continue the session: \(tries.suffix(2).map { "\($0.resume) \($0.sid)" })")
        precondition(tries[5].task.contains("中途叫停") && tries[5].task.contains("改查松吸策略"), "the restart lacks the new direction: \(tries[5].task)")
        let outcomes = store.workspace.runs.filter { $0.employeeID == fresh.id }.map(\.outcome)
        precondition(outcomes == [.stopped, .completed] && store.workspace.roles[fresh]?.thread == session, "redirect outcomes \(outcomes)")
        await store.shutdown()
        print("PASS: words reach the running task (also from the phone), a typed burst is one task, 插话并改方向 keeps the session")
    }

    /// A task sent to the wrong member: stop it, keep the queue, hand the words over. Uses a stand-in tool, never a real AI.
    @MainActor static func verifyStops(_ dir: URL) async {
        let project = dir.appendingPathComponent("stops").resolvingSymlinksInPath()
        try! FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let tool = dir.appendingPathComponent("slow-claude"), log = dir.appendingPathComponent("slow.log")
        let reply = "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"session_id\":\"\(UUID().uuidString.lowercased())\",\"result\":\"好了\"}"
        try! """
        #!/bin/sh
        # Judge by the task line only: without the memory tool (CI) the prompt also quotes the recent chat.
        task=$(cat | awk '{gsub(/\\\\n/,"\\n")}1' | awk '/用户任务：/{getline; t=$0} END{print t}')
        case "$task" in *排队任务二*) ;; *慢任务*) echo start >> '\(log.path)'; sleep 4; echo ended >> '\(log.path)';; esac
        echo '\(reply)'
        """.write(to: tool, atomically: true, encoding: .utf8)
        try! FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        func lines() -> [Substring] { ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n") }
        func until(_ done: () -> Bool) async { for _ in 0..<600 where !done() { try? await Task.sleep(for: .milliseconds(50)) } }
        let store = AppStore(storage: dir.appendingPathComponent("stops.sqlite3"))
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
        // Both wait as one 补充 bundle; taking one item back leaves the other.
        let second = send("@小错 排队任务二"), third = send("@小错 排队任务三")
        let thirdItem = store.workspace.events.last!.id
        precondition(second == third, "words for a busy member join one bundle")
        store.revise(second, of: wrong, texts: [thirdItem: ""])
        precondition(store.workspace.progress(of: first, by: wrong) == .running && store.workspace.progress(of: second, by: wrong) == .queued
                     && store.workspace.bundle(of: wrong)?.assignment.followups?.map(\.text) == ["排队任务二"], "taking one back touched another")
        store.draft = "没写完的草稿"
        guard case .dispatch(let tasks)? = store.workspace.events.first(where: { $0.runs == [first] })?.kind else { fatalError("no dispatch") }
        store.reassign(tasks[0], run: first, to: right)
        // Both members now write to the same project. Either one may win its
        // write lock, so observe the handoff before waiting for the other job.
        await until { lines().count == 2 }
        let halted = store.workspace.runs.first { $0.id == first }
        precondition(halted?.outcome == .stopped, "the wrong one was not stopped")
        precondition(store.workspace.roles[right]?.current?.assignment.instruction == "慢任务一" && store.draft == "没写完的草稿", "the words did not move: \(lines()) \(store.workspace.roles[right]?.current?.assignment.instruction ?? "-") draft \(store.draft) plan \(store.plan != nil) \(store.warning ?? "") \(store.workspace.roles[right]?.history ?? [])")
        await until { !store.running }
        precondition(store.workspace.runs.contains { $0.id == second && $0.outcome == .completed }, "the queue was lost")
        precondition(lines() == ["start", "start", "ended"], "the stopped tool kept running: \(lines())")
        precondition(store.workspace.runs.last { $0.employeeID == right.id }?.outcome == .completed && store.stopping.isEmpty)
        precondition(store.workspace.runs.first { $0.id == second }?.instruction.contains("排队任务三") == false, "a withdrawn item ran")
        await store.shutdown()
        print("PASS: stop one task, keep the queue, take back, hand over")
    }
}
