import Foundation
import MyteamCore
import MyteamDesktop

/// The remote operator with a scripted stand-in model: parsing, safety stops, input bytes,
/// interruption, takeover and the on-disk log. No network, no real screen, no paid model.
@MainActor func checkRemoteOperator() async throws {
    // Replies in the shapes small local models produce.
    var step = try OperatorReply.parse(#"好的 ```json {"say":"点开浏览器","intent":"打开 Firefox","action":"click","x":500,"y":1000} ```"#)
    precondition(step.action == .click(x: 500, y: 1000, button: .left, count: 1) && step.say == "点开浏览器")
    step = try OperatorReply.parse(#"<tool_call>{"name":"computer_use","arguments":{"action":"left_click","coordinate":[10,20]}}</tool_call>"#)
    precondition(step.action == .click(x: 10, y: 20, button: .left, count: 1))
    precondition(try! OperatorReply.parse(#"{"action":"double_click","coordinate":[1,2]}"#).action == .click(x: 1, y: 2, button: .left, count: 2))
    precondition(try! OperatorReply.parse(#"{"action":"scroll","x":5,"y":6,"direction":"up","amount":4}"#).action == .scroll(x: 5, y: 6, amount: -4))
    precondition(try! OperatorReply.parse(#"{"action":"hotkey","keys":["ctrl","l"]}"#).action == .key("ctrl+l"))
    precondition(try! OperatorReply.parse(#"{"action":"type","text":"vllm {docs}"}"#).action == .type("vllm {docs}"))
    precondition(try! OperatorReply.parse(#"{"action":"drag","x":1,"y":2,"to_x":3,"to_y":4}"#).action == .drag(x: 1, y: 2, toX: 3, toY: 4))
    precondition(try! OperatorReply.parse(#"{"action":"finish","summary":"好了"}"#).action == .done("好了"))
    for bad in ["没有动作", #"{"action":"click"}"#, #"{"action":"click","x":1200,"y":3}"#, #"{"action":"launch_missiles"}"#] {
        precondition((try? OperatorReply.parse(bad)) == nil, bad)
    }

    // Myteam's own safety stop, whatever the model believes.
    precondition(OperatorRisk.reason(for: .init(intent: "点击发送按钮", action: .click(x: 1, y: 1, button: .left, count: 1))) != nil)
    precondition(OperatorRisk.reason(for: .init(intent: "填写", action: .type("my password"))) != nil)
    precondition(OperatorRisk.reason(for: .init(intent: "清理", action: .type("sudo rm -rf /tmp/x"))) != nil)
    precondition(OperatorRisk.reason(for: .init(intent: "查看显存", action: .type("nvidia-smi --query-gpu=memory.used --format=csv"))) == nil)
    precondition(OperatorRisk.reason(for: .init(intent: "格式化", action: .type("sudo mkfs.ext4 /dev/sdb"))) != nil)
    precondition(OperatorRisk.reason(for: .init(intent: "打开浏览器", action: .click(x: 1, y: 1, button: .left, count: 1))) == nil)
    precondition(OperatorRisk.reason(for: .init(intent: "删除", action: .ask("要删除吗？"))) == nil)

    // RFB records for the Linux host: scaled coordinates, shift for capitals, releases in reverse.
    let click = try OperatorInput.sequence(for: .click(x: 1000, y: 0, button: .right, count: 1), width: 1920, height: 1080)
    precondition(click.contains(.bytes(RemoteInput.pointer(x: 1919, y: 0, mask: 4))))
    precondition(click.last == .bytes(RemoteInput.pointer(x: 1919, y: 0, mask: 0)))
    let typed = try OperatorInput.sequence(for: .type("A!"), width: 100, height: 100).compactMap { if case .bytes(let d) = $0 { d } else { nil } }
    precondition(typed == [RemoteInput.key(0xffe1, down: true), RemoteInput.key(0x41, down: true), RemoteInput.key(0x41, down: false),
                           RemoteInput.key(0xffe1, down: false), RemoteInput.key(0xffe1, down: true), RemoteInput.key(0x21, down: true),
                           RemoteInput.key(0x21, down: false), RemoteInput.key(0xffe1, down: false)])
    let combo = try OperatorInput.sequence(for: .key("ctrl+L"), width: 100, height: 100).compactMap { if case .bytes(let d) = $0 { d } else { nil } }
    precondition(combo == [RemoteInput.key(0xffe3, down: true), RemoteInput.key(0x6c, down: true),
                           RemoteInput.key(0x6c, down: false), RemoteInput.key(0xffe3, down: false)])
    precondition((try? OperatorInput.sequence(for: .type("你好"), width: 10, height: 10)) == nil)
    precondition((try? OperatorInput.sequence(for: .key("hyper+q"), width: 10, height: 10)) == nil)

    // Only the owner's own server: loopback, private network or HTTPS.
    precondition((try? LocalOperatorModel(base: "http://127.0.0.1:8000/v1", model: "m")) != nil)
    precondition((try? LocalOperatorModel(base: "http://10.77.150.30:8000/v1", model: "m")) != nil)
    precondition((try? LocalOperatorModel(base: "http://example.com/v1", model: "m")) == nil)
    precondition((try? LocalOperatorModel(base: "http://user:pw@127.0.0.1/v1", model: "m")) == nil)
    let local = try LocalOperatorModel(base: "http://127.0.0.1:8000/v1/", model: "Qwen/Qwen3-VL-8B-Instruct")
    precondition(local.endpoint.absoluteString == "http://127.0.0.1:8000/v1/chat/completions")
    let body = try local.body(OperatorRequest(turns: [.init(.owner, "打开终端")], jpeg: Data([0xff, 0xd8]), width: 8, height: 6))
    let text = String(decoding: body, as: UTF8.self)
    precondition(text.contains("data:image\\/jpeg;base64,\\/9g=") || text.contains("data:image/jpeg;base64,/9g="))
    precondition(text.contains("主人：打开终端"))
    // Holo4: function calling, the screenshot as an observation, thinking on.
    let holo = try LocalOperatorModel(base: "http://127.0.0.1:8000/v1", model: "holo4-35b-a3b")
    precondition(holo.usesTools && !local.usesTools)
    let toolJSON = try JSONSerialization.jsonObject(with: holo.body(OperatorRequest(turns: [.init(.owner, "打开终端")], jpeg: Data([0xff, 0xd8]), width: 8, height: 6))) as! [String: Any]
    precondition(toolJSON["tool_choice"] as? String == "required" && (toolJSON["tools"] as? [Any])?.count == 12)
    precondition((toolJSON["chat_template_kwargs"] as? [String: Bool])?["enable_thinking"] == true)
    let lastMessage = (toolJSON["messages"] as! [[String: Any]]).last!["content"] as! [[String: Any]]
    precondition(lastMessage.first?["text"] as? String == "<observation>\n" && lastMessage[1]["type"] as? String == "image_url")
    // A long task keeps the owner's request after it scrolls out of the recent window.
    let long = OperatorRequest(turns: [.init(.owner, "整理下载文件夹")] + (1...30).flatMap { [OperatorRequest.Turn(.model, "步\($0)"), .init(.note, "已执行")] }, jpeg: Data(), width: 8, height: 6)
    precondition(long.recent().count == 25 && long.recent().first == .init(.owner, "整理下载文件夹") && long.recent().last == .init(.note, "已执行"))
    precondition(OperatorRequest(turns: [.init(.owner, "a"), .init(.model, "b")], jpeg: Data(), width: 1, height: 1).recent().count == 2)
    let called = try LocalOperatorModel.content(Data(#"{"choices":[{"message":{"content":"<think>先找终端</think>打开终端图标","tool_calls":[{"id":"c1","type":"function","function":{"name":"double_click","arguments":"{\"element\":\"终端图标\",\"x\":40,\"y\":960}"}}]}}]}"#.utf8))
    let calledStep = try OperatorReply.parse(called)
    precondition(calledStep.action == .click(x: 40, y: 960, button: .left, count: 2) && calledStep.intent == "终端图标" && calledStep.say == "打开终端图标")
    let answered = try OperatorReply.parse(try LocalOperatorModel.content(Data(#"{"choices":[{"message":{"content":"","tool_calls":[{"function":{"name":"answer","arguments":"{\"content\":\"显卡空闲\"}"}}]}}]}"#.utf8)))
    precondition(answered.action == .done("显卡空闲"))
    precondition(try! LocalOperatorModel.content(Data(#"{"choices":[{"message":{"content":"{\"action\":\"wait\"}"}}]}"#.utf8)) == #"{"action":"wait"}"#)

    // The loop, end to end, against a fake screen.
    final class Screen { var sent: [Data] = []; var allowed = true; var captures = 0 }
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("operator-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: folder) }
    func make(_ model: ScriptedOperatorModel, _ screen: Screen, log: URL? = nil) -> RemoteOperator {
        let agent = RemoteOperator(model: model, logFolder: log,
                                   capture: { _ in screen.captures += 1; return OperatorFrame(jpeg: Data([0xff, 0xd8, 0xff]), width: 1000, height: 500) },
                                   send: { screen.sent.append($0); return true },
                                   blocker: { screen.allowed ? nil : "你正在操作" })
        agent.settle = .zero
        return agent
    }
    func settled(_ agent: RemoteOperator, _ condition: @MainActor () -> Bool) async throws {
        for _ in 0..<300 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        precondition(condition(), "operator stuck in \(agent.phase)")
    }

    // Click, then done; action logged with before and after shots.
    var screen = Screen()
    var model = ScriptedOperatorModel([#"{"say":"我点一下","intent":"打开菜单","action":"click","x":100,"y":200}"#,
                                       #"{"action":"done","summary":"菜单开了"}"#])
    var agent = make(model, screen, log: folder)
    agent.tell("打开菜单")
    try await settled(agent) { agent.phase == .done("菜单开了") }
    precondition(screen.sent.contains(RemoteInput.pointer(x: 100, y: 100, mask: 1)))
    precondition(agent.steps == 1 && model.seen.count == 2)
    precondition(model.seen[1].turns.contains { $0.role == .note && $0.text.hasPrefix("已执行") })
    guard case .action(_, "打开菜单", false)? = agent.entries.first(where: { if case .action = $0.kind { true } else { false } })?.kind,
          let logged = agent.entries.first(where: { $0.before != nil }), logged.after != nil else { preconditionFailure("no action log") }
    precondition(FileManager.default.fileExists(atPath: folder.appendingPathComponent("actions.jsonl").path))
    precondition(((try? FileManager.default.attributesOfItem(atPath: logged.before!.path)[.posixPermissions]) as? Int) == 0o600)

    // Note and zoom: notes ride along with every later step, the zoomed frame is a crop for reading,
    // and a click aimed at the crop is refused instead of landing on the wrong spot.
    screen = Screen()
    var boxes: [OperatorBox?] = []
    model = ScriptedOperatorModel([#"{"action":"note","text":"内存 30Gi"}"#, #"{"action":"zoom","x":100,"y":600,"to_x":400,"to_y":800}"#,
                                   #"{"action":"click","x":50,"y":50}"#, #"{"action":"answer","content":"内存 30Gi"}"#])
    agent = RemoteOperator(model: model, capture: { box in boxes.append(box); return OperatorFrame(jpeg: Data([0xff, 0xd8]), width: 1000, height: 500, box: box) },
                           send: { screen.sent.append($0); return true }, blocker: { nil })
    agent.settle = .zero
    agent.tell("查内存")
    try await settled(agent) { agent.phase == .done("内存 30Gi") }
    precondition(boxes == [nil, nil, OperatorBox(x: 100, y: 600, toX: 400, toY: 800), nil] && screen.sent.isEmpty)
    precondition(model.seen[1].notes == ["内存 30Gi"] && model.seen[2].zoomed && !model.seen[3].zoomed)
    precondition(model.seen[3].turns.contains { $0.text.contains("放大图上不能点击") })
    precondition(model.seen[3].history[1].text.contains("内存 30Gi") && model.seen[3].history[0].role == .owner)
    precondition((try? OperatorReply.parse(#"{"action":"zoom","x":10,"y":10,"to_x":15,"to_y":300}"#)) == nil)
    precondition(OperatorRisk.reason(for: OperatorStep(action: .note("密码框在右上角"))) == nil)

    // A risky step waits; nothing reaches the screen until the owner approves.
    screen = Screen()
    model = ScriptedOperatorModel([#"{"intent":"点击发送","action":"click","x":900,"y":900}"#, #"{"action":"done"}"#])
    agent = make(model, screen)
    agent.tell("把消息发出去")
    try await settled(agent) { agent.pending != nil }
    guard case .confirming = agent.phase else { preconditionFailure() }
    precondition(screen.sent.isEmpty)
    agent.approve()
    try await settled(agent) { if case .done = agent.phase { true } else { false } }
    precondition(!screen.sent.isEmpty)
    guard case .action(_, _, true)? = agent.entries.last(where: { if case .action = $0.kind { true } else { false } })?.kind else {
        preconditionFailure("approval not recorded")
    }

    // Declined: nothing sent, the model hears about it on the next turn.
    screen = Screen()
    model = ScriptedOperatorModel([#"{"intent":"删除文件","action":"key","keys":"delete"}"#, #"{"action":"done"}"#])
    agent = make(model, screen)
    agent.tell("清理桌面")
    try await settled(agent) { agent.pending != nil }
    agent.decline()
    precondition(screen.sent.isEmpty && agent.pending == nil)
    agent.tell("算了，什么都别删")
    try await settled(agent) { if case .done = agent.phase { true } else { false } }
    precondition(model.seen.last!.turns.contains { $0.text.contains("拒绝") } && screen.sent.isEmpty)

    // Interruption: new words cancel the slow model call and steer the very next request.
    screen = Screen()
    model = ScriptedOperatorModel([#"{"action":"click","x":1,"y":1}"#, #"{"action":"done","summary":"改做新的"}"#], delay: .milliseconds(400))
    agent = make(model, screen)
    agent.tell("打开设置")
    try await settled(agent) { model.seen.count == 1 }
    agent.tell("不要设置了，打开终端")
    try await settled(agent) { if case .done = agent.phase { true } else { false } }
    precondition(model.seen.count == 2 && model.seen[1].turns.last == .init(.owner, "不要设置了，打开终端"))
    precondition(agent.entries.filter { if case .owner = $0.kind { true } else { false } }.count == 2)

    // Takeover: the owner takes the screen; nothing more is sent until resume.
    screen = Screen()
    model = ScriptedOperatorModel([#"{"action":"wait","ms":100}"#, #"{"action":"click","x":5,"y":5}"#, #"{"action":"done"}"#],
                                  delay: .milliseconds(150))
    agent = make(model, screen)
    agent.tell("等一下再点")
    try await settled(agent) { model.seen.count == 1 }
    agent.takeover()
    screen.allowed = false
    let frozen = screen.sent.count
    try await Task.sleep(for: .milliseconds(400))
    guard case .paused = agent.phase else { preconditionFailure("not paused") }
    precondition(screen.sent.count == frozen)
    screen.allowed = true
    agent.resume()
    try await settled(agent) { if case .done = agent.phase { true } else { false } }
    precondition(model.seen.contains { $0.turns.contains { $0.text.contains("亲自操作") } })

    // Stop releases held keys and ends the loop.
    screen = Screen()
    model = ScriptedOperatorModel([#"{"action":"type","text":"hello world"}"#], delay: .milliseconds(50))
    agent = make(model, screen)
    agent.tell("打字")
    try await settled(agent) { !screen.sent.isEmpty }
    agent.stop()
    precondition(agent.phase == .stopped)
    let after = screen.sent.count
    try await Task.sleep(for: .milliseconds(200))
    precondition(screen.sent.count == after)

    // Unreadable replies retry twice, then fail without touching the screen.
    screen = Screen()
    model = ScriptedOperatorModel(["嗯", "让我想想", "还是不知道"])
    agent = make(model, screen)
    agent.tell("随便做点什么")
    try await settled(agent) { if case .failed = agent.phase { true } else { false } }
    precondition(screen.sent.isEmpty && model.seen.count == 3)
    print("PASS: remote operator replies, safety stops, RFB input, local-only endpoint, approve/decline, interruption, takeover, stop, retries, log")
}
