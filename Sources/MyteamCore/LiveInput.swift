import Foundation

/// Words for a task that is already running. The app offers them; the tool's process takes them while it accepts input
/// and confirms each one once the tool has read it. Anything never confirmed stays with the app and goes out as the next turn.
public final class LiveInput: @unchecked Sendable {
    public struct Message: Equatable, Sendable {
        public let ids: [UUID]
        public let text: String
    }
    private let lock = NSLock()
    private var accepting = false
    private var offered: [(UUID, String)] = []
    private var seen: Set<UUID> = []
    private var sessionID: UUID?
    /// Called once per confirmed message, off the main thread.
    private let confirmed: @Sendable ([UUID]) -> Void
    /// Called when the process starts taking input, so the app can offer what already waits.
    private let opened: @Sendable () -> Void

    public init(opened: @escaping @Sendable () -> Void = {}, confirmed: @escaping @Sendable ([UUID]) -> Void) {
        self.opened = opened
        self.confirmed = confirmed
    }

    /// Whether a running process is reading new input right now.
    public var isOpen: Bool { lock.withLock { accepting } }
    /// The session the tool reported while it runs, before any reply exists.
    public var thread: UUID? { lock.withLock { sessionID } }

    /// Offers owner words. Each id is offered once. False when nothing is reading them.
    @discardableResult
    public func offer(_ items: [(id: UUID, text: String)]) -> Bool {
        lock.withLock {
            guard accepting else { return false }
            for item in items where !seen.contains(item.id) {
                seen.insert(item.id)
                offered.append((item.id, item.text))
            }
            return true
        }
    }

    func open() {
        lock.withLock { accepting = true }
        opened()
    }

    /// Stops taking input. What was offered but not taken stays with the app.
    public func close() {
        lock.withLock {
            accepting = false
            for (id, _) in offered { seen.remove(id) }
            offered = []
        }
    }

    func take() -> Message? {
        lock.withLock {
            guard !offered.isEmpty else { return nil }
            let batch = offered
            offered = []
            let text = batch.count == 1 ? batch[0].1 : batch.enumerated().map { "\($0.offset + 1). \($0.element.1)" }.joined(separator: "\n")
            return Message(ids: batch.map(\.0), text: Self.wrap(text))
        }
    }

    var hasOffers: Bool { lock.withLock { !offered.isEmpty } }

    func confirm(_ ids: [UUID]) { confirmed(ids) }

    func noteThread(_ id: UUID) { lock.withLock { if sessionID == nil { sessionID = id } } }

    /// How the owner's words reach the member mid-task. As in Claude Code, the member answers them first,
    /// in a short message of its own, then goes on with the task; the marker lets the app show that answer
    /// as a reply under the owner's words instead of a line in the progress.
    static func wrap(_ text: String) -> String {
        "【老板在你工作时插话，以此为准】\n" + text + "\n"
            + "先单独发一条简短的消息回应这句话，开头写「\(answerMark)」：是问题就直接回答，是补充或纠正就说明你接下来怎么调整。"
            + "然后接着做原来的任务，不要停下，也不要把这段回应写进最终结果；已完成的部分不用重做。"
    }

    /// Starts the member's answer to words added mid-task.
    public static let answerMark = "【回复插话】"

    /// Splits a message that opens with the answer marker: the answer is its first paragraph, the rest is
    /// whatever the member went on to write. Nil when the message does not open with the marker.
    public static func answer(in message: String) -> (answer: String, rest: String)? {
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix(answerMark) else { return nil }
        let body = text.dropFirst(answerMark.count).drop { $0 == "：" || $0 == ":" || $0.isWhitespace }
        let parts = body.components(separatedBy: "\n\n")
        let answer = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !answer.isEmpty else { return nil }
        return (answer, parts.dropFirst().joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// One process's side of LiveInput: writes offered messages to stdin, reads confirmations and answers from the
/// event log, and closes stdin once the last answer is in, so the tool exits as it would without live input.
final class LiveFeed {
    private let live: LiveInput
    private let reader: FileHandle?
    private var stdin: FileHandle?
    private var unfinished = Data()
    private var written: [LiveInput.Message] = []
    private var answered: Date?
    private let started = Date()
    private let quiet: TimeInterval
    private var heard = false

    /// `quiet`: a tool that prints nothing this long reads stdin only to its end, so it gets EOF and no live input.
    init(live: LiveInput, events: URL, stdin: FileHandle?, first: Data, quiet: TimeInterval = 20) {
        self.live = live
        self.quiet = quiet
        reader = try? FileHandle(forReadingFrom: events)
        self.stdin = stdin
        if let stdin {
            // A tool that quit early must not take the app down with SIGPIPE.
            _ = fcntl(stdin.fileDescriptor, F_SETNOSIGPIPE, 1)
            do {
                try stdin.write(contentsOf: first)
                live.open()
            } catch { finish() }
        }
    }

    func pump(now: Date = Date()) {
        if let fresh = try? reader?.readToEnd(), !fresh.isEmpty {
            heard = true
            unfinished.append(fresh)
            if let end = unfinished.lastIndex(of: 10) {
                for line in unfinished[...end].split(separator: 10) { read(Data(line), now: now) }
                unfinished = Data(unfinished[unfinished.index(after: end)...])
            }
        }
        guard let stdin else { return }
        if !heard, now.timeIntervalSince(started) > quiet { finish(); return }
        if let message = live.take() {
            let line: [String: Any] = ["type": "user", "message": ["role": "user", "content": [["type": "text", "text": message.text]]]]
            guard var data = try? JSONSerialization.data(withJSONObject: line) else { return }
            data.append(10)
            do {
                try stdin.write(contentsOf: data)
                written.append(message)
            } catch { finish(); return }
        }
        // The answer is in and every message was read: no more input, so the tool ends normally.
        // A tool that never confirms gets 30 seconds after its answer; unconfirmed words stay with the app.
        if let answered, !live.hasOffers, written.isEmpty || now.timeIntervalSince(answered) > 30 { finish() }
    }

    private func read(_ line: Data, now: Date) {
        guard let event = try? JSONSerialization.jsonObject(with: line) as? [String: Any], let type = event["type"] as? String else { return }
        if type == "system" || type == "thread.started",
           let value = (event["session_id"] ?? event["thread_id"]) as? String, let id = UUID(uuidString: value) {
            live.noteThread(id)
        }
        if type == "user", let first = written.first, Self.text(of: event) == first.text {
            written.removeFirst()
            live.confirm(first.ids)
            // A message read after the answer starts another turn in the same process.
            answered = nil
        }
        if type == "result" { answered = now }
    }

    private static func text(of event: [String: Any]) -> String? {
        guard let message = event["message"] as? [String: Any] else { return nil }
        if let text = message["content"] as? String { return text }
        return (message["content"] as? [[String: Any]])?.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
    }

    func finish() {
        live.close()
        try? stdin?.close()
        stdin = nil
    }
}
