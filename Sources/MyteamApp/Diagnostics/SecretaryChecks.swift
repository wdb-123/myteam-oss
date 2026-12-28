import Foundation
import AppKit
import MyteamCore

@MainActor func verifySecretary(in dir: URL) async {
    let file = dir.appendingPathComponent("secretary.sqlite3")
    let store = AppStore(storage: file)
    store.locate = { _ in nil }
    store.switchMode(true)
    store.openChat(.secretary)
    store.prepareAgenda = false
    store.draft = "明天去机场接小陈"
    store.send()
    let preview = store.plan!
    precondition(preview.assignments.isEmpty && store.todos.isEmpty && store.workspace.events.isEmpty)
    store.plan = nil
    store.confirm(preview)
    precondition(store.todos.isEmpty && !store.draft.isEmpty)
    store.draft = "明天 16:30 去机场接小陈"
    store.send()
    precondition(store.todos.count == 1 && store.agendaTarget == store.todos.first?.due && store.draft.isEmpty)
    store.draft = "明天 16:30 去机场接小陈"
    store.send()
    precondition(store.secretaryHint != nil && store.todos.count == 1 && !store.draft.isEmpty)
    store.warning = nil
    store.draft = "今天下午三点和客户开会；让财务核算成本"
    store.send()
    precondition(store.plan == nil && store.secretaryHint != nil && store.workspace.events.isEmpty && !store.running)
    store.warning = nil
    store.filterGroup(nil)
    store.draft = "@秘书 帮我记一下明天下午三点和客户开会"
    store.send()
    precondition(store.todos.count == 2 && store.workspace.events.isEmpty && !store.running && store.routineForm == nil)
    await store.waitForSaves()
    let restored = AppStore(storage: file)
    precondition(restored.todos == store.todos && restored.workspace.events.isEmpty && restored.draft.isEmpty)
    let daily = AppStore(storage: dir.appendingPathComponent("daily-command.sqlite3"))
    daily.locate = { _ in nil }
    daily.switchMode(true)
    daily.openChat(.secretary)
    daily.draft = "/summ"
    precondition(daily.slashCommandCandidates.map(\.id) == ["summary", "summaryyesterday"])
    daily.completeSlashCommand(daily.slashCommandCandidates[0])
    precondition(daily.draft == "/summary today")
    daily.send()
    precondition(daily.business.secretaryTurns?.last?.message == "/summary today")
    await daily.secretaryJob?.value
    precondition(daily.business.secretaryTurns?.last?.response.result != nil || daily.business.secretaryTurns?.last?.response.failure != nil)
    daily.draft = "/summary yesterday"
    daily.send()
    precondition(daily.business.secretaryTurns?.last?.message == "/summary yesterday")
    await daily.secretaryJob?.value
    daily.openChat(nil)
    daily.status = [.codex: "已登录"]
    daily.draft = "@秘书 /summary today"
    daily.send()
    precondition(daily.workspace.events.contains { $0.secretaryReplyID != nil })
    await daily.secretaryJob?.value
    daily.draft = "@秘书 /summary yesterday"
    daily.send()
    precondition(daily.workspace.events.filter { $0.secretaryReplyID != nil }.count >= 2)
    await daily.secretaryJob?.value
    await verifyPrivateAgent(in: dir)
    await verifyPreparation(in: dir)
    store.draft = "明天有什么安排？"
    store.agendaTarget = nil
    store.send()
    precondition(store.agendaTarget == store.todos.first?.due && store.workspace.events.isEmpty && store.draft.isEmpty)
    for duty in ["市场", "财务"] {
        var form = newMember(duty)
        form.name = duty + "专员"
        form.directory = dir.path
        _ = try! store.saveEmployee(form)
    }
    for role in store.active + [Role.secretary] {
        store.openChat(role)
        store.draft = "查找本地项目"
        store.send()
        precondition(store.projectSession.localRequest?.member == role && store.draft.isEmpty && !store.running)
        store.projectSession.localRequest = nil
    }
    store.openChat(nil)
    store.draft = "@财务专员 /proj"
    precondition(store.slashCommandCandidates.map(\.id) == ["projects"])
    store.completeSlashCommand(store.slashCommandCandidates[0])
    store.draft += "物料"
    store.send()
    precondition(store.projectSession.localRequest?.member.title == "财务专员" && store.projectSession.localRequest?.query == "物料")
    precondition(store.workspace.events.isEmpty && store.plan == nil && !store.running)
    store.projectSession.localRequest = nil
    store.status = [.cursor: "已登录"]
    store.openChat(.secretary)
    precondition(store.secretaryModel.engine == .cursor)
    let cursor = ModelChoice(engine: .cursor, id: "composer-test")
    store.setSecretaryDefault(ModelChoice(engine: .codex))
    store.chooseModel(cursor)
    precondition(store.preferredSecretaryModel?.engine == .codex)
    store.openChat(store.active.first)
    precondition(store.chatModel == nil)
    store.openChat(nil)
    precondition(store.chatModel == cursor)
    let tool = dir.appendingPathComponent("route-test-cli")
    let script = #"""
    #!/bin/sh
    set -eu
    case " $* " in *" --mode ask --sandbox enabled --trust --model composer-test "*) ;; *) exit 1;; esac
    prompt=$(cat)
    case "$prompt" in *小陈*|*机场*|*myteam-memory*) exit 2;; esac
    case "$prompt" in
      *项目统筹秘书*)
        echo '{"type":"result","session_id":"75CD3CB1-816B-412E-86A0-18265C9CB156","result":"{\"index\":2,\"reason\":\"先确定尺寸才能选型。\",\"next\":\"请研发复核尺寸。\"}"}'
        exit 0;;
      *分工秘书*紫桉*)
        echo '{"type":"result","session_id":"75CD3CB1-816B-412E-86A0-18265C9CB156","result":"[{\"index\":1,\"task\":\"调研竞品\"},{\"index\":2,\"task\":\"核算预算\"}]"}'
        exit 0;;
      *分派秘书*蓝桉*) ;; *) exit 3;; esac
    echo '{"type":"result","session_id":"75CD3CB1-816B-412E-86A0-18265C9CB156","result":"1"}'
    """#
    try! Data(script.utf8).write(to: tool)
    try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
    store.locate = { $0 == .cursor ? tool : nil }
    store.draft = "蓝桉"
    let candidate = store.workspace.routingCandidates(for: store.draft).first
    store.send()
    await store.routingJob?.value
    precondition(candidate != nil && store.plan?.assignments.first?.role == candidate)
    precondition(store.plan?.assignments.first?.instruction == "蓝桉" && store.workspace.events.isEmpty)
    store.plan = nil
    store.draft = "@秘书 请拆分紫桉的启动工作"
    store.send()
    await store.routingJob?.value
    precondition(store.plan?.assignments.map(\.instruction) == ["调研竞品", "核算预算"] && store.workspace.events.isEmpty)
    store.plan = nil
    try! store.updateBusiness { book in
        try book.collectProject("松木选型", summary: "样机选型", keys: [])
        try book.collectProject("松木测量", summary: "需要复核尺寸", keys: [])
    }
    let options = store.planningOptions(store.todaysOptions)
    precondition(options.count == 2)
    store.planToday()
    await store.secretaryJob?.value
    precondition(store.focus == options[1] && !store.planningBrief && store.workspace.events.isEmpty, "ranking must not dispatch")
    store.skip(options[1])
    precondition(store.focus == options[0] && store.review(for: store.todaysOptions) == nil)
    store.locate = { _ in nil }
    print("PASS: isolated Cursor routing returns an employee suggestion for review without submitting work")
    store.draft = "让市场调研竞品，财务核算成本；帮我记一下后天上午十点和小陈开会"
    store.send()
    guard let plan = store.plan else { fatalError(store.warning ?? "mixed request not recognized") }
    precondition(plan.assignments.count == 2 && !plan.text.contains("小陈") && plan.personal?.minute == 600)
    precondition(plan.assignments.allSatisfy { $0.modelChoice == cursor })
    store.confirm(plan)
    for task in plan.assignments { store.cancel(task.role) }
    precondition(store.todos.count == 3 && store.draft.isEmpty && store.workspace.events.count == 2)
    precondition(!String(describing: store.workspace.events).contains("小陈"))
    await store.waitForSaves()
    for _ in 0..<150 where store.running { try? await Task.sleep(for: .milliseconds(40)) }
    let workers = dir.appendingPathComponent("multi-worker-cli")
    let workerScript = #"""
    #!/bin/sh
    set -eu
    prompt=$(cat)
    case "$prompt" in
      *"市场专员 角色"*"【项目资料结束】"*"用户任务："*"准备宣传文案"*) reply="文案已准备";;
      *"财务专员 角色"*"【项目资料结束】"*"用户任务："*"核算投入"*) reply="投入已核算";;
      *) exit 8;;
    esac
    printf '{"type":"result","session_id":"%s","result":"%s"}\n' "$(uuidgen)" "$reply"
    """#
    try! Data(workerScript.utf8).write(to: workers)
    try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: workers.path)
    store.locate = { $0 == .cursor ? workers : nil }
    store.signedIn = { $0 == .cursor }
    store.draft = "@市场专员 准备宣传文案，@财"
    store.mention(store.active.first { $0.title == "财务专员" }!)
    store.draft += "核算投入"
    precondition(store.draft == "@市场专员 准备宣传文案，@财务专员 核算投入")
    store.send()
    if let preview = store.plan { store.confirm(preview) }
    guard case .dispatch(let tasks)? = store.workspace.events.last?.kind else { fatalError("missing multi-dispatch") }
    precondition(tasks.map(\.instruction) == ["准备宣传文案", "核算投入"] && store.draft.isEmpty)
    for _ in 0..<250 where store.running { try? await Task.sleep(for: .milliseconds(40)) }
    await store.waitForSaves()
    let replies = AppStore(storage: file).workspace.events.suffix(2).compactMap { event -> String? in
        if case .report(let role, let message, _) = event.kind { return role.title + message }
        return nil
    }
    precondition(Set(replies) == ["市场专员文案已准备", "财务专员投入已核算"], "worker replies \(replies)")
    print("PASS: secretary model splits unassigned work for review, second picker preserves first task, group submits both")
    print("PASS: secretary personal-only mode, cancel, duplicate, calendar navigation, SQLite reopen and private/team separation")
}

@MainActor private func verifyPreparation(in dir: URL) async {
    let file = dir.appendingPathComponent("brief.sqlite3")
    let store = AppStore(storage: file)
    store.switchMode(true)
    store.locate = { _ in nil }
    store.openChat(nil)
    store.draft = "明天下午三点和客户开会，帮我准备报价谈判提纲"
    store.send()
    precondition(store.todos.count == 1 && store.todos[0].text == "和客户开会" && store.plan == nil && store.running)
    await store.secretaryJob?.value
    let failed = store.todos[0]
    precondition(failed.preparation?.failure != nil && failed.preparationRequest == "帮我准备报价谈判提纲")
    store.draft = "明天15:00去机场接小陈"
    store.send()
    precondition(store.plan != nil && store.todos.count == 1 && !store.running)
    store.plan = nil
    store.draft = "明天上午10点去上海出差"
    store.send()
    await store.secretaryJob?.value
    let tool = dir.appendingPathComponent("assistant-cli")
    let code = #"""
    #!/bin/sh
    set -eu
    case " $* " in *" --sandbox read-only "*" --ephemeral "*) ;; *) exit 3;; esac
    while [ "$1" != "--output-last-message" ]; do shift; done
    prompt=$(cat)
    case "$prompt" in *上海*|*小陈*|*myteam-memory*) exit 4;; esac
    case "$prompt" in *和客户开会*报价谈判提纲*) ;; *) exit 5;; esac
    echo '## 会前准备' > "$2"
    echo '{"type":"thread.started","thread_id":"75CD3CB1-816B-412E-86A0-18265C9CB156"}'
    """#
    try! Data(code.utf8).write(to: tool)
    try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
    store.locate = { _ in tool }
    store.status = [.codex: "已登录"]
    store.prepareAgain(failed, using: ModelChoice(engine: .codex))
    await store.secretaryJob?.value
    await store.waitForSaves()
    let loaded = AppStore(storage: file)
    precondition(loaded.todos.count == 2 && loaded.todos[0].preparation?.result == "## 会前准备")
    precondition(loaded.todos[0].preparation?.failure == nil && loaded.workspace.events.isEmpty && !store.running)
    let cursorTool = dir.appendingPathComponent("cursor-test-cli")
    let cursorScript = #"""
    #!/bin/sh
    set -eu
    case "$PWD" in */myteam-agenda-*) ;; *) exit 1;; esac
    case " $* " in *" --force "*|*" --resume "*|*" disabled "*) exit 2;; esac
    case " $* " in *" --mode ask --sandbox enabled --trust --model composer-test "*) ;; *) exit 3;; esac
    prompt=$(cat)
    case "$prompt" in *上海*|*小陈*|*myteam-memory*) exit 4;; esac
    case "$prompt" in *和客户开会*报价谈判提纲*) ;; *) exit 5;; esac
    echo '{"type":"result","session_id":"75CD3CB1-816B-412E-86A0-18265C9CB156","result":"## Cursor 会前提纲"}'
    """#
    try! Data(cursorScript.utf8).write(to: cursorTool)
    try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: cursorTool.path)
    store.locate = { $0 == .cursor ? cursorTool : nil }
    store.status = [.cursor: "已登录"]
    let cursor = ModelChoice(engine: .cursor, id: "composer-test")
    store.openChat(.secretary)
    store.chooseModel(cursor)
    store.prepareAgain(store.todos[0], using: store.secretaryModel)
    await store.secretaryJob?.value
    await store.waitForSaves()
    let updated = AppStore(storage: file)
    let latest = updated.todos[0].preparation
    precondition(latest?.model == cursor && latest?.result == "## Cursor 会前提纲" && latest?.failure == nil)
    precondition(updated.workspace.events.isEmpty && !store.running)
    print("PASS: Cursor secretary uses the chosen model and one isolated appointment without a prior thread")
    print("PASS: personal agent saves first, detects conflict, survives missing model, retries with scoped read-only CLI, persists briefing")
}

@MainActor private func verifyPrivateAgent(in dir: URL) async {
    let file = dir.appendingPathComponent("private-chat.sqlite3")
    let store = AppStore(storage: file)
    store.switchMode(true)
    store.openChat(.secretary)
    let tool = dir.appendingPathComponent("test-secretary-router")
    let code = #"""
    #!/bin/sh
    set -eu
    case "$PWD" in */myteam-agenda-*) ;; *) exit 2;; esac
    case " $* " in *" --sandbox read-only "*" --ephemeral "*) ;; *) exit 3;; esac
    case " $* " in *" resume "*) exit 4;; *myteam-memory*) case "$*" in *--references*discover:*) ;; *) exit 10;; esac;; esac
    case "$*" in *'web_search="live"'*) ;; *) exit 6;; esac
    count=0
    image=0
    for arg in "$@"; do
      if test "$image" = 1; then
        test -s "$arg"
        count=$((count+1))
        image=0
      fi
      if test "$arg" = "--image"; then image=1; fi
    done
    while [ "$1" != "--output-last-message" ]; do shift; done
    prompt=$(cat)
    if test "$count" = 2; then
      case "$prompt" in *这是JD*岗位资料样本*) ;; *) exit 7;; esac
      echo '{"reply":"已读两张图片和文本。"}' > "$2"
    elif test "$count" = 1; then
      case "$prompt" in *请分析所附资料*) ;; *) exit 8;; esac
      echo '{"reply":"已读单图。"}' > "$2"
    else
    case "$prompt" in
      *团队群聊秘书*今天用*gent*)
        case "$prompt" in *天马行空*|*已读单图*) exit 12;; *日内记录样本*) echo '{"reply":"群聊核实了日内记录。"}' > "$2";; *) exit 13;; esac;;
      *今天用agent*)
        case "$prompt" in *日内记录样本*) echo '{"reply":"查到了日内记录。"}' > "$2";; *) exit 11;; esac;;
      *已读两张图片和文本*继续讲岗位*)
        case "$prompt" in *岗位资料样本*) exit 9;; esac
        echo '{"reply":"可以继续。"}' > "$2";;
      *mecaka*你帮记录*搜一下*)
        echo '{"reply":"已整理面试资料，请核对时间。","appointment":{"title":"mecaka 面试","date":"2026-12-19","start":"13:00","end":"14:00","timeZone":"Asia/Shanghai","kind":"会议"}}' > "$2";;
      *天马行空*接着说*)
        echo '{"reply":"继续回答。","showDay":"2026-12-19"}' > "$2";;
      *天马行空*)
        echo '{"type":"item.completed","item":{"type":"reasoning","text":"private"}}'
        echo '{"type":"item.completed","item":{"type":"agent_message","phase":"commentary","text":"sample"}}'
        sleep 0.6
        echo '{"reply":"可以直接说。"}' > "$2";;
      *) exit 5;;
    esac
    fi
    echo '{"type":"thread.started","thread_id":"75CD3CB1-816B-412E-86A0-18265C9CB156"}'
    """#
    try! Data(code.utf8).write(to: tool)
    try! FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: tool.path)
    store.locate = { _ in tool }
    store.status = [.codex: "已登录"]
    store.draft = "天马行空"
    let editor = MessageView(frame: NSRect(x: 0, y: 0, width: 400, height: 60))
    editor.store = store
    editor.string = store.draft
    let enter = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
        timestamp: 0, windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36)!
    editor.keyDown(with: enter)
    precondition(store.warning == nil && store.plan == nil && store.draft.isEmpty)
    for _ in 0..<150 where store.secretaryJob != nil && !store.runCoordinator.secretarySteps.contains(AgentStep(.say, "sample")) {
        try? await Task.sleep(for: .milliseconds(20))
    }
    precondition(store.inbox.pending.isEmpty && store.runCoordinator.secretarySteps.contains(AgentStep(.say, "sample")))
    precondition(!store.runCoordinator.secretarySteps.contains(AgentStep(.say, "private")))
    await store.secretaryJob?.value
    precondition(store.business.secretaryTurns?.last?.response.result == "可以直接说。")
    precondition(store.runCoordinator.secretarySteps.isEmpty && store.inbox.pending == [.init(store.business.secretaryTurns!.last!.id, .secretary)])
    store.draft = "接着说，换个角度"
    store.send()
    await store.secretaryJob?.value
    precondition(store.business.secretaryTurns?.last?.agendaDay != nil)
    let original = "我今天北京时间下午一点到两点有一个面试。 是关于mecaka 的 一个数据公司，你帮记录 然后帮我搜一下这家公司是做什么的？"
    store.draft = original
    precondition(store.secretaryRequest(store.draft) == nil)
    store.send()
    await store.secretaryJob?.value
    let turn = store.business.secretaryTurns!.last!
    precondition(turn.message == original && turn.proposal?.durationMinutes == 60)
    precondition(store.todos.isEmpty && store.workspace.events.isEmpty && store.warning == nil)
    store.resolveAppointment(turn, save: true)
    store.resolveAppointment(turn, save: true)
    await store.waitForSaves()
    let restored = AppStore(storage: file)
    precondition(restored.business.secretaryTurns?.count == 3 && restored.todos.count == 1)
    precondition(restored.workspace.events.isEmpty && restored.todos.first?.text == "mecaka 面试")
    print("PASS: private secretary routes raw free text and followups via isolated agent, previews scoped calendar action and persists once")
    let board = NSPasteboard.withUniqueName()
    defer { board.releaseGlobally() }
    let bitmap = NSBitmapImageRep(data: Portrait.pokemonImages[EmployeeAvatar.chikorita]!.tiffRepresentation!)!
    let sample = bitmap.representation(using: .png, properties: [:])!
    let jpeg = bitmap.representation(using: .jpeg, properties: [:])!
    precondition(board.setData(sample, forType: .png))
    editor.pasteboardProvider = { board }
    editor.paste(nil)
    store.attach([try! ChatFile(name: "JD.jpg", data: jpeg)])
    let document = NSAttributedString(string: "岗位资料样本\n负责设备验收")
    let word = try! document.data(from: NSRange(location: 0, length: document.length),
                                  documentAttributes: [.documentType: NSAttributedString.DocumentType.officeOpenXML])
    let documentURL = dir.appendingPathComponent("岗位说明.docx")
    try! word.write(to: documentURL)
    board.clearContents()
    precondition(board.writeObjects([documentURL as NSURL]))
    editor.paste(nil)
    let files = store.attachments
    precondition(files.count == 3 && files[2].label == "岗位说明.docx（提取文字）")
    store.draft = "这是JD"
    store.chooseModel(ModelChoice(engine: .cursor))
    store.send()
    precondition(store.attachments == files && store.draft == "这是JD" && store.secretaryHint != nil)
    store.chooseModel(ModelChoice(engine: .codex))
    editor.keyDown(with: enter)
    precondition(store.draft.isEmpty && store.attachments.isEmpty && store.secretaryHint == nil)
    await store.secretaryJob?.value
    let jd = store.business.secretaryTurns!.last!
    precondition(jd.web && jd.attachments == files && jd.response.result == "已读两张图片和文本。")
    store.draft = "继续讲岗位"
    store.send()
    await store.secretaryJob?.value
    precondition(store.business.secretaryTurns?.last?.response.result == "可以继续。")
    store.updateFiles([files[0]])
    store.locate = { _ in nil }
    store.send()
    await store.secretaryJob?.value
    let failed = store.business.secretaryTurns!.last!
    precondition(failed.response.failure != nil && failed.attachments == [files[0]])
    store.locate = { _ in tool }
    store.retrySecretary(failed)
    await store.secretaryJob?.value
    await store.waitForSaves()
    let reopened = AppStore(storage: file)
    precondition(reopened.business.secretaryTurns?.last?.response.result == "已读单图。")
    precondition(reopened.attachments.isEmpty && reopened.workspace.events.isEmpty && reopened.todos.count == 1)
    precondition((try? reopened.attachedFile(files[0]).imageData) == sample)
    precondition((try? reopened.attachedFile(files[1]).imageData) == jpeg)
    precondition((try? reopened.attachedFile(files[2]).ref) == files[2])
    let db = try! TeamDatabase(url: file)
    let sampleSession = try! JSONDecoder().decode(ToolSession.self, from: JSONSerialization.data(withJSONObject: [
        "engine": Engine.codex.rawValue, "session": "day", "title": "工作记录", "folder": "/test/project", "remote": false,
        "changed": 2, "exchanges": 1, "topics": [], "secret": false, "glimpse": ["测试"], "stamp": "r5 fixture"
    ]))
    try! db.keep(sampleSession, [SavedTurn(key: "1", user: "日内记录样本", reply: "已核实", date: Date())])
    store.draft = "是说我今天用agent 做了什么事情"
    store.send()
    await store.secretaryJob?.value
    await store.waitForSaves()
    let review = AppStore(storage: file).business.secretaryTurns!.last!
    precondition(review.response.result == "查到了日内记录。" && review.activity?.first?.contains("Codex 1") == true)
    store.openChat(nil)
    precondition(!store.personalOnly && store.groupFilter == nil && store.workspace.events.isEmpty)
    let count = store.business.secretaryTurns?.count
    store.draft = "@"
    store.mention(store.workspace.secretary)
    precondition(store.draft == "@秘书 " && store.groupFilter == nil)
    for question in ["我今天用 Agent 做了什么事情", "@秘书 我今天用 Agent 做了什么事情"] {
        store.draft = question
        store.send()
        await store.secretaryJob?.value
        await store.waitForSaves()
        let reopened = AppStore(storage: file)
        guard let event = reopened.workspace.events.last, case .report(let owner, let message, _) = event.kind else {
            fatalError("missing group reply")
        }
        precondition(owner == .secretary && message == "群聊核实了日内记录。" && event.secretaryActivity?.first?.contains("Codex 1") == true)
        precondition(reopened.workspace.question(before: event) == question && reopened.business.secretaryTurns?.count == count)
    }
    store.attach([try! ChatFile(name: "群聊样本.png", data: sample)])
    let image = store.attachments[0]
    store.draft = "@秘书 请分析所附资料"
    store.send()
    precondition(store.workspace.events.last?.secretaryFiles == [image])
    await store.secretaryJob?.value
    await store.waitForSaves()
    let publicChat = AppStore(storage: file)
    precondition((try? publicChat.attachedFile(image).imageData) == sample)
    guard case .report(_, "已读单图。", _)? = publicChat.workspace.events.last?.kind else { fatalError("group file lost") }
    print("PASS: group secretary day review with and without @, no private prompt history, persisted activity")
    print("PASS: secretary day review, persisted activity and return to group")
    print("PASS: secretary web defaults, pasted PNG + JPEG + DOCX, image-only retry, follow-up and private SQLite reopen")
}
