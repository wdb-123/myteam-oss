import Foundation
import MyteamCore

/// What the owner says while a member works: one 补充 bundle, edits, take-back, decision answers, delivery into the
/// running task, 插话并改方向 and quick bursts. Workspace only; no agent runs.
@MainActor func checkFollowups() throws {
    var office = Workspace(live: true)
    var form = EmployeeForm()
    form.directory = FileManager.default.currentDirectoryPath; form.unit = .engineering; form.name = "耿鬼"; form.job = "机械臂"; form.words = "耿鬼"
    let cto = try office.upsert(form)
    let first = office.submit("修右臂放置", to: cto)[0]
    expect(office.submit("实际是插好了，被松吸策略拦住了", to: cto).isEmpty, "a busy member does not start another turn")
    office.submit("先别动阈值", to: cto, automatic: true)
    office.submit("阈值改成 12 mm", to: cto)
    let pending = office.roles[cto]?.pending ?? []
    guard let bundle = office.bundle(of: cto), let items = bundle.assignment.followups else { fatalError("no bundle") }
    expect(pending.count == 2 && pending.first?.id == bundle.id, "one bundle, ahead of handed-out work: \(pending.map(\.assignment.instruction))")
    expect(items.map(\.text) == ["实际是插好了，被松吸策略拦住了", "阈值改成 12 mm"], "bundle keeps order")
    let text = bundle.assignment.instruction
    expect(text.hasPrefix("你工作时老板补充了") && text.contains("以后面的为准") && text.contains("1. 实际是插好了")
           && text.range(of: "1. ")!.lowerBound < text.range(of: "2. 阈值改成 12 mm")!.lowerBound, "bundle text: \(text)")
    let rows = office.events.filter { $0.runs == [bundle.id] }
    expect(rows.map(\.id) == items.map(\.id) && rows.allSatisfy { $0.direct == true }, "each message keeps its own row, linked to the bundle")
    expect(office.progress(of: bundle.id, by: cto) == .queued, "the bundle waits")

    // A decision answer joins the same bundle, without the trailing 请据此继续.
    _ = office.finish(first, summary: "做了一半\n```myteam-ask\n问题：要不要关闭 aligned_model_release？\n选项：关闭\n选项：保留\n```")
    expect(office.roles[cto]?.current?.id == bundle.id, "the bundle is the next turn")
    office.submit("继续标定", to: cto)
    guard let ask = office.openDecisions.first(where: { $0.employeeID == cto.id }) else { fatalError("no question") }
    _ = try office.answer(ask, with: "关闭，只做高度检查")
    guard let second = office.bundle(of: cto), let asked = second.assignment.followups else { fatalError("answer did not join") }
    expect(office.roles[cto]?.pending.count == 2 && asked.count == 2 && asked[1].text.contains("我的决定：关闭，只做高度检查"), "answer joins the bundle")
    expect(!second.assignment.instruction.contains("请据此继续"), "the bundle asks once to continue")
    expect(office.openDecisions.first { $0.id == ask.id } == nil, "the question is answered")

    // Edit one item, remove another, then take everything back.
    expect(office.revise(second.id, of: cto, texts: [asked[0].id: "继续标定左臂"]), "edit")
    expect(office.bundle(of: cto)?.assignment.followups?.map(\.text).first == "继续标定左臂" && office.bundle(of: cto)?.assignment.instruction.contains("继续标定左臂") == true, "edited text is what goes out")
    expect(office.revise(second.id, of: cto, texts: [asked[1].id: " "]) && office.bundle(of: cto)?.assignment.followups?.count == 1, "an emptied item is removed")
    expect(office.revise(second.id, of: cto, texts: [asked[0].id: ""]) && office.bundle(of: cto) == nil, "an emptied bundle is withdrawn")
    expect(office.roles[cto]?.pending.count == 1, "handed-out work stays")
    office.submit("再补一句", to: cto)
    guard let third = office.bundle(of: cto) else { fatalError("no bundle") }
    expect(office.withdraw(third.id, from: cto) && office.bundle(of: cto) == nil, "withdraw the whole bundle")

    // Delivered into the running task: it leaves the bundle and is not sent again.
    office.submit("顺便看下日志", to: cto)
    office.submit("日志在 /var/log/arm", to: cto)
    guard let live = office.bundle(of: cto), let heard = live.assignment.followups, let running = office.roles[cto]?.current else { fatalError("no bundle") }
    expect(office.absorb([heard[0].id], into: running.id, of: cto), "absorb one")
    expect(office.bundle(of: cto)?.assignment.followups?.map(\.id) == [heard[1].id] && office.delivered(heard[0].id, to: cto), "the rest still waits")
    expect(!office.absorb([heard[0].id], into: UUID(), of: cto), "only the running task absorbs")
    expect(office.absorb([heard[1].id], into: running.id, of: cto) && office.bundle(of: cto) == nil, "all delivered, nothing queued")
    let after = office.finish(running, summary: "好")
    expect(after?.assignment.instruction == "先别动阈值" && !office.delivered(heard[0].id, to: cto), "delivery ends with the run")

    // 插话并改方向: the words go first with the cut-short task, the session is kept, the stop starts it at once.
    guard let now = office.roles[cto]?.current else { fatalError("nothing running") }
    office.submit("别查日志了", to: cto)
    let session = UUID()
    expect(office.roles[cto]?.thread == nil, "fresh session before")
    guard let turn = office.redirect(now, text: "改查松吸策略", thread: session, engine: office.roles[cto]?.engine) else { fatalError("no redirect") }
    let redirected = office.roles[cto]?.pending.first
    expect(redirected?.id == turn && redirected?.assignment.redirected == "先别动阈值", "redirect bundle goes first")
    expect(redirected?.assignment.instruction.contains("中途叫停") == true && redirected?.assignment.instruction.contains("不要回退") == true
           && redirected?.assignment.followups?.map(\.text) == ["别查日志了", "改查松吸策略"], "redirect keeps the waiting words: \(redirected?.assignment.instruction ?? "")")
    expect(office.roles[cto]?.thread == session, "the session the tool opened is kept")
    let restarted = office.halt(now, reason: "已停止。老板插话改方向")
    expect(restarted?.id == turn && office.roles[cto]?.current?.id == turn && office.runs.last?.outcome == .stopped, "the stop starts the redirect")
    expect(office.redirect(now, text: "x", thread: nil, engine: nil) == nil, "a finished task cannot be redirected")

    // Words sent before the task launched fold into it.
    _ = office.finish(restarted!, summary: "好")
    let burst = office.submit("第一句", to: cto)[0]
    office.submit("第二句", to: cto)
    expect(office.fold(into: burst.id, of: cto), "fold")
    expect(office.roles[cto]?.current?.id == burst.id && office.roles[cto]?.current?.assignment.instruction == "第一句\n\n第二句"
           && office.bundle(of: cto) == nil, "one task from a quick burst")

    // Files keep their own task.
    let ref = try ChatFile(name: "notes.txt", data: Data("x".utf8)).ref
    office.submit("看附件", attachments: [ref], to: cto)
    expect(office.bundle(of: cto) == nil && office.roles[cto]?.pending.last?.assignment.attachments == [ref], "attachments queue separately")

    // A bundle survives the archive.
    office.submit("存一下", to: cto)
    let data = try JSONEncoder().encode(office.roles[cto]!)
    let back = try JSONDecoder().decode(RoleState.self, from: data)
    expect(back.pending.first?.assignment.followups?.map(\.text) == ["存一下"], "bundle persists")
    print("PASS: 补充 bundle order, decision answers, edit and withdraw, delivery, redirect keeps session, burst fold")
}

/// Live input against a stand-in Claude Code: delivered mid-turn, refused after the turn, never confirmed by a tool that stops early.
@MainActor func checkLiveInput() async throws {
    let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: home) }
    let tool = home.appendingPathComponent("claude")
    try #"""
    #!/bin/sh
    # Emit the protocol handshake before launching Python. A cold Xcode
    # interpreter can take longer than the offline fixture's silent-tool limit.
    printf '%s\n' '{"type":"system","subtype":"init","session_id":"8f0c6f8e-2a64-4b8e-9d2c-4c8a3f0f6a11"}'
    exec /usr/bin/python3 -I "$0.py" "$@"
    """#.write(to: tool, atomically: true, encoding: .utf8)
    try #"""
    import json, sys
    sid = "8f0c6f8e-2a64-4b8e-9d2c-4c8a3f0f6a11"
    def text(event):
        c = event["message"]["content"]
        return c if isinstance(c, str) else "".join(b.get("text", "") for b in c)
    def say(o): print(json.dumps(o), flush=True)
    def result(value):
        say({"type": "result", "subtype": "success", "is_error": False, "session_id": sid, "result": value})
    def receive():
        line = sys.stdin.buffer.readline()
        if not line: sys.exit("unexpected EOF before input")
        event = json.loads(line)
        if "--replay-user-messages" in sys.argv: say(event)
        return text(event)
    # Only read the initial request on the early-exit path. No daemon thread
    # can hold Python's buffered stdin lock while the interpreter shuts down.
    if "早退" in receive():
        result("早退了")
        sys.exit(0)
    # Reply only after the follow-up, then wait for the client to close stdin.
    result("完成｜" + receive())
    for line in sys.stdin.buffer:
        event = json.loads(line)
        if "--replay-user-messages" in sys.argv: say(event)
        result("再答：" + text(event))
    """#.write(to: tool.appendingPathExtension("py"), atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
    let client = AgentClient.$offlineFixture.withValue(true) { AgentClient(engine: .claude, executable: tool) }
    final class Box: @unchecked Sendable {
        let lock = NSLock(); var ids: [UUID] = []; var opened = 0
        func add(_ found: [UUID]) { lock.withLock { ids += found } }
        func open() { lock.withLock { opened += 1 } }
        var seen: [UUID] { lock.withLock { ids } }
    }
    // Mid-turn: the words reach the same answer, confirmed once.
    let box = Box(), live = LiveInput(opened: box.open, confirmed: box.add)
    let word = UUID()
    let job = Task { try await client.run(Assignment(role: .workstation, instruction: "慢慢做"), directory: home.path, thread: nil, timeout: .seconds(30), live: live) }
    // Opening stdin alone does not mean the client has consumed the init event.
    for _ in 0..<200 where live.thread == nil { try await Task.sleep(for: .milliseconds(50)) }
    expect(live.thread != nil && live.isOpen && box.opened == 1, "live input opens with the process")
    expect(live.offer([(id: word, text: "补充一")]) && live.offer([(id: word, text: "补充一")]), "offer while it works")
    let reply = try await job.value
    expect(reply.text.contains("完成｜") && reply.text.contains("补充一") && !reply.text.contains("再答"), "delivered mid-turn into the same answer: \(reply.text)")
    expect(box.seen == [word], "confirmed exactly once: \(box.seen)")
    expect(live.thread?.uuidString.lowercased() == "8f0c6f8e-2a64-4b8e-9d2c-4c8a3f0f6a11", "the session is known while it runs")
    expect(!live.isOpen && !live.offer([(id: UUID(), text: "太晚")]), "after the turn nothing is taken; the app keeps the bundle")

    // A tool that ends before reading: nothing is confirmed, and the app does not crash on the closed pipe.
    let quiet = Box(), early = LiveInput(confirmed: quiet.add)
    let gone = Task { try await client.run(Assignment(role: .workstation, instruction: "早退"), directory: home.path, thread: nil, timeout: .seconds(30), live: early) }
    for _ in 0..<100 where !early.isOpen { try await Task.sleep(for: .milliseconds(20)) }
    _ = early.offer([(id: UUID(), text: "没人听")])
    let short = try await gone.value
    expect(short.text == "早退了" && quiet.seen.isEmpty, "unconfirmed words stay with the app: \(short.text) \(quiet.seen)")
    print("PASS: live input mid-turn, confirmation, refused after the turn, early exit falls back")
}

/// Live input for Codex against a stand-in app server: steered into the running turn, refused after it,
/// a resumed session kept, and a server that starts a tool Myteam did not grant falls back to codex exec before any work.
@MainActor func checkCodexSteering() async throws {
    let home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
    defer { try? FileManager.default.removeItem(at: home) }
    let log = home.appendingPathComponent("calls.log")
    let script = #"""
    import json, sys, uuid
    LOG = sys.argv[0] + ".log"
    def note(s):
        with open(LOG, "a") as f: f.write(s + "\n")
    args = sys.argv[1:]
    if args and args[0] == "exec":
        # The fallback: codex exec prints JSONL and writes the last message.
        out = args[args.index("--output-last-message") + 1]
        prompt = sys.stdin.read()
        note("exec")
        tid = str(uuid.uuid4())
        print(json.dumps({"type": "thread.started", "thread_id": tid}), flush=True)
        open(out, "w").write("exec 完成")
        print(json.dumps({"type": "turn.completed", "usage": {"input_tokens": 1, "cached_input_tokens": 0, "output_tokens": 1}}), flush=True)
        sys.exit(0)
    note("server " + " ".join(args))
    def say(o): print(json.dumps(o), flush=True)
    def recv():
        line = sys.stdin.readline()
        return json.loads(line) if line else None
    tid, prompt, steered = None, "", []
    while True:
        m = recv()
        if m is None: sys.exit(0)
        method, mid, p = m.get("method"), m.get("id"), m.get("params", {})
        if method == "initialize": say({"id": mid, "result": {"userAgent": "stand-in"}})
        elif method == "model/list": say({"id": mid, "result": {"data": [{"id": "m1", "model": "m1", "isDefault": True, "defaultReasoningEffort": "low"}]}})
        elif method in ("thread/start", "thread/resume"):
            tid = p.get("threadId") or str(uuid.uuid4())
            note(method + " model=" + str(p.get("model")) + " sandbox=" + str(p.get("sandbox")) + " approval=" + str(p.get("approvalPolicy")))
            say({"id": mid, "result": {"thread": {"id": tid}}})
            if "FOREIGN" in " ".join(args) or (p.get("cwd") or "").endswith("foreign"):
                say({"method": "mcpServer/startupStatus/updated", "params": {"name": "node_repl", "status": "starting"}})
        elif method == "turn/start":
            prompt = p["input"][0]["text"]
            note("turn effort=" + str(p.get("effort")) + " tier=" + str(p.get("serviceTierForTurn")))
            say({"id": mid, "result": {"turn": {"id": "t1"}}})
            say({"method": "turn/started", "params": {"threadId": tid, "turn": {"id": "t1"}}})
            say({"method": "item/started", "params": {"item": {"type": "commandExecution", "command": "/bin/zsh -lc 'sleep 1'"}}})
            if "早退" in prompt:
                say({"method": "item/completed", "params": {"item": {"type": "agentMessage", "text": "早退了", "phase": "final_answer"}}})
                say({"method": "turn/completed", "params": {"threadId": tid, "turn": {"id": "t1", "status": "completed"}}})
        elif method == "turn/steer":
            if p.get("expectedTurnId") != "t1":
                say({"id": mid, "error": {"code": -32600, "message": "turn mismatch"}}); continue
            steered.append(p["input"][0]["text"])
            say({"id": mid, "result": {"turnId": "t1"}})
            say({"method": "item/completed", "params": {"item": {"type": "userMessage", "content": p["input"]}}})
            say({"method": "item/completed", "params": {"item": {"type": "fileChange", "changes": [{"path": "a.txt", "kind": "add", "diff": ""}]}}})
            say({"method": "item/completed", "params": {"item": {"type": "agentMessage", "text": "完成｜" + "｜".join(steered), "phase": "final_answer"}}})
            say({"method": "thread/tokenUsage/updated", "params": {"threadId": tid, "turnId": "t1", "tokenUsage": {"total": {"inputTokens": 10, "cachedInputTokens": 2, "outputTokens": 3, "reasoningOutputTokens": 1, "totalTokens": 13}, "last": {}}}})
            say({"method": "turn/completed", "params": {"threadId": tid, "turn": {"id": "t1", "status": "completed"}}})
    """#
    func tool(_ name: String) throws -> URL {
        let url = home.appendingPathComponent(name)
        try "#!/bin/sh\nexec /usr/bin/python3 -I \"$0.py\" \"$@\"\n".write(to: url, atomically: true, encoding: .utf8)
        try script.write(to: url.appendingPathExtension("py"), atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: url.path)
        return url
    }
    func calls(_ url: URL) -> [String] {
        ((try? String(contentsOf: URL(fileURLWithPath: url.path + ".py.log"), encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }
    _ = log
    final class Box: @unchecked Sendable {
        let lock = NSLock(); var ids: [UUID] = []
        func add(_ found: [UUID]) { lock.withLock { ids += found } }
        var seen: [UUID] { lock.withLock { ids } }
    }
    try await CodexServer.$allowed.withValue(true) {
        let codex = try tool("codex")
        let client = AgentClient.$offlineFixture.withValue(true) { AgentClient(engine: .codex, executable: codex) }

        // Mid-turn: the words are steered into the running turn and the same answer uses them.
        let box = Box(), live = LiveInput(confirmed: box.add), word = UUID()
        let steps = Box()
        let job = Task { try await client.run(Assignment(role: .workstation, instruction: "慢慢做"), directory: home.path, thread: nil, timeout: .seconds(30), live: live,
                                              progress: { found in if found.contains(where: { $0.kind == .edit }) { steps.add([UUID()]) } }) }
        for _ in 0..<200 where !live.isOpen { try await Task.sleep(for: .milliseconds(25)) }
        expect(live.isOpen && live.thread != nil, "the turn takes words once it starts")
        expect(live.offer([(id: word, text: "补充一")]), "offer while it works")
        let reply = try await job.value
        expect(reply.text.contains("完成｜") && reply.text.contains("补充一"), "steered into the same answer: \(reply.text)")
        expect(box.seen == [word], "confirmed exactly once: \(box.seen)")
        expect(reply.thread == live.thread && reply.usage != nil, "session and usage read as from codex exec")
        expect(!steps.seen.isEmpty, "the server's file change shows as a step")
        expect(!live.isOpen && !live.offer([(id: UUID(), text: "太晚")]), "after the turn the app keeps the words")
        let first = calls(codex)
        expect(first.contains { $0.hasPrefix("server app-server --stdio") && $0.contains("--disable plugins") && $0.contains("notify=[]") },
               "the owner's own Codex setup is switched off: \(first)")
        expect(first.contains("thread/start model=m1 sandbox=read-only approval=never") && first.contains("turn effort=low tier=default"),
               "Codex's default model, not the owner's: \(first)")

        // A resumed session stays the same session.
        let again = LiveInput(confirmed: { _ in })
        let resumed = try await client.run(Assignment(role: .workstation, instruction: "早退"), directory: home.path, thread: reply.thread, timeout: .seconds(30), live: again)
        expect(resumed.text == "早退了" && resumed.thread == reply.thread && calls(codex).contains { $0.hasPrefix("thread/resume") }, "resume keeps the session: \(resumed.text)")

        // A tool Myteam did not grant starts before the turn: nothing ran, codex exec does the task, and this Codex stays on exec.
        let foreign = home.appendingPathComponent("foreign")
        try FileManager.default.createDirectory(at: foreign, withIntermediateDirectories: false)
        let other = try tool("codex-foreign")
        let guarded = AgentClient.$offlineFixture.withValue(true) { AgentClient(engine: .codex, executable: other) }
        let fallback = try await guarded.run(Assignment(role: .workstation, instruction: "慢慢做"), directory: foreign.path, thread: nil, timeout: .seconds(30),
                                             live: LiveInput(confirmed: { _ in }))
        let tried = calls(other)
        expect(fallback.text == "exec 完成" && tried.first?.hasPrefix("server") == true && tried.last == "exec" && !tried.contains { $0.hasPrefix("turn") },
               "a foreign tool falls back before any turn: \(tried) \(fallback.text)")
        expect(!CodexServer.usable(other, fixture: true), "that Codex stays on exec until Myteam restarts")
    }
    print("PASS: Codex live input through the app server: steer, confirm, resume, foreign tool falls back to exec")
}
