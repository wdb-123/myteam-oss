import Foundation
import Observation
import MyteamCore

/// A frame prepared for the model: a downscaled JPEG and the remote screen's real pixel size.
public struct OperatorFrame: Sendable {
    public let jpeg: Data
    public let width: Int
    public let height: Int
    /// Set when the JPEG is a crop of this box rather than the whole screen.
    public var box: OperatorBox?
    public init(jpeg: Data, width: Int, height: Int, box: OperatorBox? = nil) {
        self.jpeg = jpeg
        self.width = width
        self.height = height
        self.box = box
    }
}

/// A region of the screen in the model's 0...1000 coordinates.
public struct OperatorBox: Equatable, Sendable {
    public let x, y, toX, toY: Int
    public init(x: Int, y: Int, toX: Int, toY: Int) { self.x = x; self.y = y; self.toX = toX; self.toY = toY }
}

public struct OperatorEntry: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case owner(String)
        case say(String)
        case action(label: String, intent: String, confirmed: Bool)
        case note(String)
    }
    public let id = UUID()
    public let date = Date()
    public let kind: Kind
    public var before: URL?
    public var after: URL?
}

public enum OperatorPhase: Equatable, Sendable {
    case idle, thinking, acting
    case confirming(String)
    case asking(String)
    case paused(String)
    case done(String)
    case failed(String)
    case stopped

    public var label: String {
        switch self {
        case .idle: "等你下指令"
        case .thinking: "AI 在看屏幕"
        case .acting: "AI 在操作"
        case .confirming: "等你确认"
        case .asking: "AI 在问你"
        case .paused: "已暂停"
        case .done: "已完成"
        case .failed: "出错了"
        case .stopped: "已停止"
        }
    }
    public var busy: Bool { self == .thinking || self == .acting }
    public var isPaused: Bool { if case .paused = self { true } else { false } }
}

/// The owner's words steer, the model proposes, Myteam checks and executes. Runs on the main actor
/// next to the desktop session; only the model call leaves it. The model never holds the input channel.
@MainActor @Observable public final class RemoteOperator {
    public private(set) var phase: OperatorPhase = .idle
    public private(set) var entries: [OperatorEntry] = []
    public private(set) var pending: OperatorStep?
    public private(set) var steps = 0
    public private(set) var lastStepSeconds: Double?
    public var stepLimit = 40
    public var settle: Duration = .milliseconds(350)

    @ObservationIgnored public let model: any OperatorModel
    /// The newest frame, or with a box (0...1000) a full-resolution crop of it for `zoom`.
    @ObservationIgnored private let capture: @MainActor (OperatorBox?) async -> OperatorFrame?
    @ObservationIgnored private let send: @MainActor (Data) -> Bool
    /// Nil when the operator may send input now, otherwise why not.
    @ObservationIgnored private let blocker: @MainActor () -> String?
    @ObservationIgnored private let logFolder: URL?
    @ObservationIgnored private var turns: [OperatorRequest.Turn] = []
    @ObservationIgnored private var notes: [String] = []
    @ObservationIgnored private var zoom: OperatorBox?
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var held = Set<UInt32>()
    @ObservationIgnored private var pointer: (x: Int, y: Int, mask: UInt8) = (0, 0, 0)

    public init(model: any OperatorModel, logFolder: URL? = nil,
                capture: @escaping @MainActor (OperatorBox?) async -> OperatorFrame?,
                send: @escaping @MainActor (Data) -> Bool,
                blocker: @escaping @MainActor () -> String?) {
        self.model = model
        self.logFolder = logFolder
        self.capture = capture
        self.send = send
        self.blocker = blocker
        if let logFolder {
            try? FileManager.default.createDirectory(at: logFolder, withIntermediateDirectories: true,
                                                     attributes: [.posixPermissions: 0o700])
        }
    }

    // MARK: Owner controls

    /// New words from the owner. Mid-step they cancel the model call and steer the next step at once.
    public func tell(_ text: String) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        entries.append(OperatorEntry(kind: .owner(words)))
        if pending != nil {
            pending = nil
            turns.append(.init(.note, "主人没有批准上一步，改说了新的要求。"))
        }
        turns.append(.init(.owner, words))
        restart()
    }

    public func approve() {
        guard let step = pending else { return }
        pending = nil
        abort()
        let current = generation
        task = Task { [weak self] in
            guard let self else { return }
            guard await self.execute(step, confirmed: true, generation: current) else { return }
            await self.run(current)
        }
    }

    public func decline() {
        guard let step = pending else { return }
        pending = nil
        entries.append(OperatorEntry(kind: .note("已拒绝：\(step.action.label)")))
        turns.append(.init(.note, "主人拒绝了这一步（\(step.action.label)）。不要再做这一步，等主人的新要求。"))
        phase = .asking("已拒绝这一步。告诉我接下来怎么做。")
    }

    /// The owner touched the remote screen or pressed take over. Nothing more is sent until resume.
    public func takeover() {
        guard phase != .stopped else { return }
        abort()
        pending = nil
        if case .paused = phase { return }
        phase = .paused("你已接管。点「继续」让 AI 接着做。")
        entries.append(OperatorEntry(kind: .note("你接管了屏幕，AI 已暂停。")))
    }

    public func resume() {
        guard case .paused = phase else { return }
        turns.append(.init(.note, "主人刚才亲自操作过屏幕，以新截图为准。"))
        restart()
    }

    public func stop() {
        abort()
        pending = nil
        phase = .stopped
        entries.append(OperatorEntry(kind: .note("已停止。")))
    }

    // MARK: Loop

    private func restart() {
        abort()
        let current = generation
        task = Task { [weak self] in await self?.run(current) }
    }

    /// Cancel the step in flight and let go of anything the operator holds down.
    private func abort() {
        generation += 1
        task?.cancel()
        task = nil
        release()
    }

    private func release() {
        for symbol in held { _ = send(RemoteInput.key(symbol, down: false)) }
        held.removeAll()
        if pointer.mask != 0 { _ = send(RemoteInput.pointer(x: pointer.x, y: pointer.y, mask: 0)) }
        pointer.mask = 0
    }

    private func live(_ current: Int) -> Bool { current == generation && !Task.isCancelled }

    private func run(_ current: Int) async {
        var failures = 0
        var stepsThisTurn = 0
        while live(current) {
            if let reason = blocker() {
                phase = .paused(reason)
                return
            }
            phase = .thinking
            let started = Date()
            let box = zoom
            zoom = nil
            guard let frame = await capture(box), live(current) else {
                if live(current) { phase = .failed("没有拿到远程画面。") }
                return
            }
            let raw: String
            do {
                var request = OperatorRequest(turns: turns, jpeg: frame.jpeg, width: frame.width, height: frame.height)
                request.notes = notes
                request.zoomed = box != nil
                raw = try await model.reply(to: request)
            } catch {
                if live(current) {
                    phase = .failed("本地模型出错：\(error.localizedDescription)")
                    entries.append(OperatorEntry(kind: .note("本地模型出错：\(error.localizedDescription)")))
                }
                return
            }
            guard live(current) else { return }
            lastStepSeconds = Date().timeIntervalSince(started)
            let step: OperatorStep
            do { step = try OperatorReply.parse(raw) } catch {
                failures += 1
                let reason = (error as? OperatorReply.Invalid)?.reason ?? "格式不对"
                guard failures <= 2 else {
                    phase = .failed("模型连续三次没给出能执行的动作：\(reason)")
                    return
                }
                turns.append(.init(.note, "上一条回复无法执行：\(reason) 只回复一个 JSON 对象。"))
                continue
            }
            failures = 0
            turns.append(.init(.model, String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(600))))
            if !step.say.isEmpty, entries.last?.kind != .say(step.say) { entries.append(OperatorEntry(kind: .say(step.say))) }
            switch step.action {
            case .done(let summary):
                phase = .done(summary.isEmpty ? "做完了。" : summary)
                return
            case .ask(let question):
                phase = .asking(question.isEmpty ? "需要你回答。" : question)
                return
            case .note(let text):
                notes.append(text)
                entries.append(OperatorEntry(kind: .note("AI 记下：\(text)")))
                turns.append(.init(.note, "已记下。"))
                stepsThisTurn += 1
                if stepsThisTurn >= stepLimit { phase = .asking("已经连续操作 \(stepLimit) 步，要我继续吗？"); return }
                continue
            case .zoom(let x, let y, let a, let b):
                zoom = OperatorBox(x: x, y: y, toX: a, toY: b)
                turns.append(.init(.note, "下一张是放大的区域。"))
                stepsThisTurn += 1
                if stepsThisTurn >= stepLimit { phase = .asking("已经连续操作 \(stepLimit) 步，要我继续吗？"); return }
                continue
            default: break
            }
            // A zoomed frame is a crop: its coordinates are not the screen's.
            if box != nil, step.action.pointsAtScreen {
                turns.append(.init(.note, "放大图上不能点击，这一步没执行。下一张是整屏。"))
                continue
            }
            if let reason = OperatorRisk.reason(for: step) {
                pending = step
                phase = .confirming(reason)
                return
            }
            guard await execute(step, confirmed: false, generation: current, before: frame) else { return }
            stepsThisTurn += 1
            if stepsThisTurn >= stepLimit {
                phase = .asking("已经连续操作 \(stepLimit) 步，要我继续吗？")
                return
            }
        }
    }

    /// False when the loop must stop: interrupted, channel closed or the owner took over.
    private func execute(_ step: OperatorStep, confirmed: Bool, generation current: Int, before: OperatorFrame? = nil) async -> Bool {
        let frame: OperatorFrame?
        if let before, before.box == nil { frame = before } else { frame = await capture(nil) }
        guard live(current), let frame else { return false }
        let inputs: [OperatorInput]
        do { inputs = try OperatorInput.sequence(for: step.action, width: frame.width, height: frame.height) } catch {
            let reason = error.localizedDescription
            entries.append(OperatorEntry(kind: .note(reason)))
            turns.append(.init(.note, "这一步没法执行：\(reason)"))
            return true
        }
        phase = .acting
        var entry = OperatorEntry(kind: .action(label: step.action.label, intent: step.intent, confirmed: confirmed))
        entry.before = save(frame.jpeg, entry.id, "before")
        for input in inputs {
            guard live(current), blocker() == nil else {
                release()
                if live(current) { takeover() }
                return false
            }
            switch input {
            case .bytes(let data):
                track(data)
                guard send(data) else {
                    phase = .failed("远程连接已断开。")
                    return false
                }
            case .pause(let ms):
                try? await Task.sleep(for: .milliseconds(ms))
            }
        }
        steps += 1
        try? await Task.sleep(for: settle)
        guard live(current) else { return false }
        if step.action.touchesScreen, let after = await capture(nil) { entry.after = save(after.jpeg, entry.id, "after") }
        entries.append(entry)
        appendLog(entry, step)
        turns.append(.init(.note, "已执行：\(step.action.label)。看新截图确认结果。"))
        return live(current)
    }

    private func track(_ data: Data) {
        let bytes = [UInt8](data)
        if bytes.count == 8, bytes[0] == 4 {
            let symbol = bytes[4...7].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
            if bytes[1] == 1 { held.insert(symbol) } else { held.remove(symbol) }
        } else if bytes.count == 6, bytes[0] == 5 {
            pointer = (Int(bytes[2]) << 8 | Int(bytes[3]), Int(bytes[4]) << 8 | Int(bytes[5]), bytes[1] & 7)
        }
    }

    private func save(_ jpeg: Data, _ id: UUID, _ suffix: String) -> URL? {
        guard let logFolder, !jpeg.isEmpty else { return nil }
        let url = logFolder.appendingPathComponent("\(id.uuidString.prefix(8))-\(suffix).jpg")
        do {
            try jpeg.write(to: url, options: [.atomic])
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return url
        } catch { return nil }
    }

    private func appendLog(_ entry: OperatorEntry, _ step: OperatorStep) {
        guard let logFolder else { return }
        let line: [String: Any] = [
            "time": ISO8601DateFormatter().string(from: entry.date), "action": step.action.label,
            "intent": step.intent, "say": step.say, "model": model.name,
            "before": entry.before?.lastPathComponent ?? "", "after": entry.after?.lastPathComponent ?? "",
        ]
        guard var data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]) else { return }
        data.append(0x0a)
        let url = logFolder.appendingPathComponent("actions.jsonl")
        if let handle = try? FileHandle(forWritingTo: url) {
            defer { try? handle.close() }
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: data)
        } else {
            try? data.write(to: url)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}
