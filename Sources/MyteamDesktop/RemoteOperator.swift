import Foundation
import MyteamCore

/// One step the operator model proposes for the remote screen.
/// Coordinates are 0...1000 of the visible frame, the convention Qwen-VL and GUI models use.
public enum OperatorAction: Equatable, Sendable {
    public enum Button: String, Sendable { case left, right, middle }
    case click(x: Int, y: Int, button: Button, count: Int)
    case drag(x: Int, y: Int, toX: Int, toY: Int)
    /// Positive amounts scroll down, negative up. One unit is one wheel notch.
    case scroll(x: Int, y: Int, amount: Int)
    case key(String)
    case type(String)
    case wait(milliseconds: Int)
    case ask(String)
    case done(String)
    /// Write down a result read on screen; kept for the rest of the task.
    case note(String)
    /// Show this box (0...1000) at full resolution in the next frame, for reading small text.
    case zoom(x: Int, y: Int, toX: Int, toY: Int)

    /// Short Chinese label for the action log.
    public var label: String {
        switch self {
        case .click(let x, let y, let button, let count):
            let kind = button == .right ? "右键" : (button == .middle ? "中键" : (count > 1 ? "双击" : "点击"))
            return "\(kind) (\(x), \(y))"
        case .drag(let x, let y, let a, let b): return "拖动 (\(x), \(y)) → (\(a), \(b))"
        case .scroll(_, _, let amount): return amount > 0 ? "向下滚动 \(amount)" : "向上滚动 \(-amount)"
        case .key(let combo): return "按键 \(combo)"
        case .type(let text): return "输入「\(text.prefix(40))\(text.count > 40 ? "…" : "")」"
        case .wait(let ms): return "等待 \(ms) 毫秒"
        case .ask(let question): return "提问：\(question)"
        case .done(let summary): return "完成：\(summary)"
        case .note(let text): return "记下：\(text.prefix(80))"
        case .zoom(let x, let y, let a, let b): return "放大 (\(x), \(y)) → (\(a), \(b))"
        }
    }
    /// Steps that touch the remote machine. Ask, done and wait do not.
    public var touchesScreen: Bool {
        switch self {
        case .click, .drag, .scroll, .key, .type: true
        case .wait, .ask, .done, .note, .zoom: false
        }
    }
    /// Steps whose coordinates refer to the full screen.
    public var pointsAtScreen: Bool {
        switch self {
        case .click, .drag, .scroll: true
        default: false
        }
    }
}

public struct OperatorStep: Equatable, Sendable {
    public var say: String
    public var intent: String
    public var action: OperatorAction
    public init(say: String = "", intent: String = "", action: OperatorAction) {
        self.say = say
        self.intent = intent
        self.action = action
    }
}

/// Reads the model's reply. Small local models wrap JSON in prose, fences or Qwen
/// `<tool_call>` tags, and name actions in a few styles; accept those, reject anything else.
public enum OperatorReply {
    public struct Invalid: Error, LocalizedError {
        public let reason: String
        public var errorDescription: String? { reason }
    }

    public static func parse(_ text: String) throws -> OperatorStep {
        guard let object = firstObject(in: text),
              let data = object.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw Invalid(reason: "回复里没有 JSON 动作。")
        }
        // Qwen tool calls: {"name": "computer_use", "arguments": {...}}
        var fields = json
        if let arguments = json["arguments"] as? [String: Any] {
            fields = arguments
            for key in ["say", "intent"] where fields[key] == nil { fields[key] = json[key] }
        }
        let say = string(fields["say"]) ?? string(fields["thought"]) ?? ""
        let intent = string(fields["intent"]) ?? string(fields["reason"]) ?? string(fields["element"]) ?? say
        guard let name = string(fields["action"])?.lowercased().replacingOccurrences(of: "-", with: "_") else {
            throw Invalid(reason: "缺少 action 字段。")
        }
        let point = coordinate(fields, "coordinate", x: "x", y: "y")
        func located() throws -> (Int, Int) {
            guard let point else { throw Invalid(reason: "\(name) 缺少坐标。") }
            return point
        }
        let action: OperatorAction
        switch name {
        case "click", "left_click", "tap":
            let (x, y) = try located()
            let button = OperatorAction.Button(rawValue: string(fields["button"])?.lowercased() ?? "left") ?? .left
            action = .click(x: x, y: y, button: button, count: min(3, max(1, int(fields["count"]) ?? 1)))
        case "double_click":
            let (x, y) = try located()
            action = .click(x: x, y: y, button: .left, count: 2)
        case "right_click":
            let (x, y) = try located()
            action = .click(x: x, y: y, button: .right, count: 1)
        case "middle_click":
            let (x, y) = try located()
            action = .click(x: x, y: y, button: .middle, count: 1)
        case "drag", "left_click_drag":
            let (x, y) = try located()
            guard let end = coordinate(fields, "coordinate2", x: "to_x", y: "to_y")
                    ?? coordinate(fields, "to", x: "end_x", y: "end_y") else {
                throw Invalid(reason: "drag 缺少终点。")
            }
            action = .drag(x: x, y: y, toX: end.0, toY: end.1)
        case "scroll":
            let (x, y) = point ?? (500, 500)
            var amount = int(fields["amount"]) ?? int(fields["pixels"]).map { $0 / 100 } ?? 3
            if let direction = string(fields["direction"])?.lowercased(), direction == "up" { amount = -abs(amount) }
            else if string(fields["direction"])?.lowercased() == "down" { amount = abs(amount) }
            guard amount != 0 else { throw Invalid(reason: "scroll 的 amount 不能为 0。") }
            action = .scroll(x: x, y: y, amount: max(-15, min(15, amount)))
        case "key", "hotkey", "key_press", "press":
            let keys = string(fields["keys"]) ?? string(fields["key"]) ?? (fields["keys"] as? [String])?.joined(separator: "+")
            guard let keys, !keys.isEmpty else { throw Invalid(reason: "key 缺少 keys。") }
            action = .key(keys)
        case "type", "type_text", "input":
            guard let text = string(fields["text"]), !text.isEmpty else { throw Invalid(reason: "type 缺少 text。") }
            action = .type(text)
        case "wait":
            let ms = int(fields["ms"]) ?? int(fields["milliseconds"]) ?? (int(fields["time"]).map { $0 * 1000 }) ?? 1000
            action = .wait(milliseconds: max(100, min(5000, ms)))
        case "ask", "ask_owner", "call_user":
            action = .ask(string(fields["question"]) ?? string(fields["text"]) ?? say)
        case "note", "remember", "memo":
            guard let text = string(fields["text"]) ?? string(fields["content"]), !text.isEmpty else { throw Invalid(reason: "note 缺少 text。") }
            action = .note(String(text.prefix(300)))
        case "zoom", "zoom_in":
            let (x, y) = try located()
            guard let end = coordinate(fields, "coordinate2", x: "to_x", y: "to_y") else { throw Invalid(reason: "zoom 缺少右下角。") }
            guard abs(end.0 - x) >= 20, abs(end.1 - y) >= 20 else { throw Invalid(reason: "zoom 的框太小。") }
            action = .zoom(x: min(x, end.0), y: min(y, end.1), toX: max(x, end.0), toY: max(y, end.1))
        case "done", "finish", "terminate", "stop", "answer":
            action = .done(string(fields["summary"]) ?? string(fields["content"]) ?? string(fields["text"]) ?? say)
        default:
            throw Invalid(reason: "不支持的动作 \(name)。")
        }
        if case .click(let x, let y, _, _) = action { try check(x, y) }
        if case .drag(let x, let y, let a, let b) = action { try check(x, y); try check(a, b) }
        if case .scroll(let x, let y, _) = action { try check(x, y) }
        if case .zoom(let x, let y, let a, let b) = action { try check(x, y); try check(a, b) }
        return OperatorStep(say: say, intent: intent, action: action)
    }

    private static func check(_ x: Int, _ y: Int) throws {
        guard (0...1000).contains(x), (0...1000).contains(y) else { throw Invalid(reason: "坐标超出 0–1000。") }
    }
    private static func string(_ value: Any?) -> String? {
        (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
    private static func int(_ value: Any?) -> Int? {
        if let n = value as? NSNumber { return n.intValue }
        if let s = value as? String { return Int(s) }
        return nil
    }
    private static func coordinate(_ fields: [String: Any], _ pair: String, x: String, y: String) -> (Int, Int)? {
        if let list = fields[pair] as? [Any], list.count == 2, let a = int(list[0]), let b = int(list[1]) { return (a, b) }
        if let a = int(fields[x]), let b = int(fields[y]) { return (a, b) }
        return nil
    }
    /// The first balanced `{...}` outside string literals.
    static func firstObject(in text: String) -> String? {
        let chars = Array(text)
        guard let start = chars.firstIndex(of: "{") else { return nil }
        var depth = 0, quoted = false, escaped = false
        for i in start..<chars.count {
            let c = chars[i]
            if quoted {
                if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { quoted = false }
                continue
            }
            if c == "\"" { quoted = true }
            else if c == "{" { depth += 1 }
            else if c == "}" {
                depth -= 1
                if depth == 0 { return String(chars[start...i]) }
            }
        }
        return nil
    }
}

/// Myteam's own check, independent of the model's judgement. A match pauses for the owner.
public enum OperatorRisk {
    static let words = [
        "发送", "发出", "发消息", "回复消息", "群发", "删除", "移除", "清空", "卸载", "格式化", "覆盖",
        "付款", "支付", "购买", "下单", "结账", "转账", "充值", "打款", "汇款",
        "密码", "口令", "密钥", "验证码", "私钥", "令牌", "提交", "发布", "发帖", "上传", "授权",
        "send", "delete", "remove", "erase", "wipe", "uninstall", "format ", "mkfs", "pay", "purchase", "buy",
        "checkout", "transfer", "password", "passcode", "passphrase", "secret", "token", "api key",
        "apikey", "credential", "submit", "publish", "post ", "upload", "sudo", "rm -", "shutdown", "reboot",
    ]

    /// Why the owner must approve this step, or nil.
    public static func reason(for step: OperatorStep) -> String? {
        guard step.action.touchesScreen else { return nil }
        var text = (step.intent + " " + step.say).lowercased()
        if case .type(let typed) = step.action { text += " " + typed.lowercased() }
        if case .key(let combo) = step.action { text += " " + combo.lowercased() }
        if let word = words.first(where: { text.contains($0) }) {
            return "这一步涉及「\(word.trimmingCharacters(in: .whitespaces))」，需要你确认。"
        }
        return nil
    }
}

/// Bytes for the Linux host's input channel (RFB key and pointer records), with pauses between groups.
public enum OperatorInput: Equatable, Sendable {
    case bytes(Data)
    case pause(milliseconds: Int)

    public struct Unsupported: Error, LocalizedError {
        public let reason: String
        public var errorDescription: String? { reason }
    }

    static let named: [String: UInt32] = [
        "enter": 0xff0d, "return": 0xff0d, "tab": 0xff09, "esc": 0xff1b, "escape": 0xff1b,
        "backspace": 0xff08, "delete": 0xffff, "del": 0xffff, "insert": 0xff63, "home": 0xff50, "end": 0xff57,
        "pageup": 0xff55, "page_up": 0xff55, "pagedown": 0xff56, "page_down": 0xff56,
        "left": 0xff51, "up": 0xff52, "right": 0xff53, "down": 0xff54, "space": 0x20,
        "ctrl": 0xffe3, "control": 0xffe3, "shift": 0xffe1, "alt": 0xffe9, "option": 0xffe9,
        "super": 0xffeb, "win": 0xffeb, "meta": 0xffeb, "cmd": 0xffeb, "command": 0xffeb,
    ]
    static let modifiers: Set<UInt32> = [0xffe3, 0xffe1, 0xffe9, 0xffeb]
    static let shifted = Set("~!@#$%^&*()_+{}|:\"<>?")

    static func symbol(_ name: String) throws -> UInt32 {
        let key = name.lowercased()
        if let code = named[key] { return code }
        if key.count >= 2, key.hasPrefix("f"), let n = Int(key.dropFirst()), (1...12).contains(n) { return 0xffbd + UInt32(n) }
        if name.count == 1, let scalar = name.unicodeScalars.first, scalar.isASCII, scalar.value >= 32 {
            return UInt32(scalar.value)
        }
        throw Unsupported(reason: "不认识的按键「\(name)」。")
    }

    /// Converts a step for a remote screen of `width` x `height` pixels.
    public static func sequence(for action: OperatorAction, width: Int, height: Int) throws -> [OperatorInput] {
        func px(_ x: Int, _ y: Int) -> (Int, Int) {
            (Int((Double(x) / 1000 * Double(width - 1)).rounded()), Int((Double(y) / 1000 * Double(height - 1)).rounded()))
        }
        func pointer(_ p: (Int, Int), _ mask: UInt8) -> OperatorInput { .bytes(RemoteInput.pointer(x: p.0, y: p.1, mask: mask)) }
        func key(_ s: UInt32, _ down: Bool) -> OperatorInput { .bytes(RemoteInput.key(s, down: down)) }
        switch action {
        case .click(let x, let y, let button, let count):
            let p = px(x, y), mask: UInt8 = button == .left ? 1 : (button == .middle ? 2 : 4)
            var out: [OperatorInput] = [pointer(p, 0), .pause(milliseconds: 30)]
            for i in 0..<count {
                if i > 0 { out.append(.pause(milliseconds: 60)) }
                out += [pointer(p, mask), .pause(milliseconds: 25), pointer(p, 0)]
            }
            return out
        case .drag(let x, let y, let a, let b):
            let from = px(x, y), to = px(a, b)
            var out: [OperatorInput] = [pointer(from, 0), .pause(milliseconds: 30), pointer(from, 1), .pause(milliseconds: 60)]
            for i in 1...10 {
                let t = Double(i) / 10
                out += [pointer((from.0 + Int(Double(to.0 - from.0) * t), from.1 + Int(Double(to.1 - from.1) * t)), 1),
                        .pause(milliseconds: 16)]
            }
            return out + [pointer(to, 0)]
        case .scroll(let x, let y, let amount):
            let p = px(x, y), wheel: UInt8 = amount > 0 ? 16 : 8
            var out: [OperatorInput] = [pointer(p, 0)]
            for _ in 0..<abs(amount) { out += [pointer(p, wheel), pointer(p, 0), .pause(milliseconds: 20)] }
            return out
        case .key(let combo):
            let parts = combo.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard !parts.isEmpty, parts.count <= 4 else { throw Unsupported(reason: "组合键格式不对：\(combo)") }
            var symbols = try parts.map { try symbol($0) }
            // A lone letter is the unshifted key; X applies shift only when it is held.
            if let last = symbols.last, (0x41...0x5a).contains(last) { symbols[symbols.count - 1] = last + 0x20 }
            return symbols.map { key($0, true) } + [.pause(milliseconds: 20)] + symbols.reversed().map { key($0, false) }
        case .type(let text):
            guard text.count <= 500 else { throw Unsupported(reason: "一次最多输入 500 个字符。") }
            var out: [OperatorInput] = []
            for ch in text {
                let symbol: UInt32
                if ch == "\n" { symbol = 0xff0d }
                else if ch == "\t" { symbol = 0xff09 }
                else if let s = ch.unicodeScalars.first, ch.unicodeScalars.count == 1, s.isASCII, s.value >= 32, s.value < 127 { symbol = s.value }
                else { throw Unsupported(reason: "暂时只能输入英文、数字和符号，不能输入「\(ch)」。中文请你接管输入。") }
                let shift = ch.isUppercase || shifted.contains(ch)
                if shift { out.append(key(0xffe1, true)) }
                out += [key(symbol, true), key(symbol, false)]
                if shift { out.append(key(0xffe1, false)) }
                out.append(.pause(milliseconds: 8))
            }
            return out
        case .wait(let ms): return [.pause(milliseconds: ms)]
        case .ask, .done, .note, .zoom: return []
        }
    }
}
