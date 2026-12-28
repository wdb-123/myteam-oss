import CryptoKit
import Foundation

/// What a member's own tool session has already been told. A continued
/// conversation still holds the opening identity, rules and material, so the
/// next turn carries only the user's words and what changed since.
package struct PromptLedger: Sendable {
    /// Periodic refresh for non-chat workflows only. Member chat uses session identity and deltas.
    package static let refreshEvery = 8
    package static let variable = "MYTEAM_PROMPT_LEDGER"

    package struct Entry: Codable, Equatable, Sendable {
        /// Part name → fingerprint of what the session last received.
        package var parts: [String: String]
        /// Turns since the whole set was last sent, that turn included.
        package var turns: Int
    }

    /// One piece of the prompt. Stable pieces are sent again only when they change.
    package struct Part: Sendable {
        package let key: String
        package let text: String
        package let stable: Bool
        var contextSize: Int {
            switch key {
            case "companyRules", "company", "notes", "relay", "delta", "original", "references": text.count
            default: 0
            }
        }
        /// Said when a stable piece the session holds is gone, so its old copy stops applying.
        package let retired: String?
        /// Said in place of an unchanged stable piece, for rules the reply format depends on.
        package let reminder: String?
        package init(_ key: String, _ text: String, stable: Bool = true, retired: String? = nil, reminder: String? = nil) {
            (self.key, self.text, self.stable, self.retired, self.reminder) = (key, text, stable, retired, reminder)
        }
    }

    package let folder: URL

    package init(folder: URL) { self.folder = folder }

    package static var standard: PromptLedger {
        if let path = ProcessInfo.processInfo.environment[variable], !path.isEmpty {
            return PromptLedger(folder: URL(fileURLWithPath: path, isDirectory: true))
        }
        if AgentClient.offlineFixture {
            return PromptLedger(folder: FileManager.default.temporaryDirectory.appendingPathComponent("myteam-prompts-\(getpid())", isDirectory: true))
        }
        return PromptLedger(folder: URL.applicationSupportDirectory.appendingPathComponent("Myteam/Prompts", isDirectory: true))
    }

    private func file(_ thread: UUID, _ engine: Engine) -> URL {
        let tag = engine == .codex ? "codex" : engine == .cursor ? "cursor" : "claude"
        return folder.appendingPathComponent("\(tag)-\(thread.uuidString.lowercased()).json")
    }

    package func entry(_ thread: UUID, _ engine: Engine) -> Entry? {
        guard let data = try? Data(contentsOf: file(thread, engine)) else { return nil }
        return try? JSONDecoder().decode(Entry.self, from: data)
    }

    package func save(_ entry: Entry, _ thread: UUID, _ engine: Engine) {
        let fm = FileManager.default
        let target = file(thread, engine)
        if !fm.fileExists(atPath: target.path) { prune() }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard let data = try? JSONEncoder().encode(entry) else { return }
        try? data.write(to: target, options: .atomic)
    }

    /// Sessions untouched for two months are not continued any more.
    private func prune() {
        let fm = FileManager.default
        guard let names = try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey]) else { return }
        let cutoff = Date().addingTimeInterval(-60 * 86_400)
        for item in names where item.pathExtension == "json" {
            if let changed = try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, changed < cutoff {
                try? fm.removeItem(at: item)
            }
        }
    }

    package static func fingerprint(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// The text to send and the record to keep once the turn succeeds.
    /// Without a record the session is new, or unknown to Myteam, and gets everything.
    package static func compose(_ parts: [Part], known: Entry?, opener: String, chat: Bool = false) -> (text: String, entry: Entry, full: Bool, characters: Int) {
        let full = known == nil || (!chat && known!.turns >= refreshEvery)
        var kept: [String: String] = [:]
        var lines: [String] = []
        var characters = 0
        for part in parts {
            let text = part.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard part.stable else {
                if !text.isEmpty { lines.append(part.text); characters += part.contextSize }
                continue
            }
            if text.isEmpty {
                if !full, known?.parts[part.key] != nil, let retired = part.retired { lines.append(retired) }
                continue
            }
            let print = fingerprint(text)
            kept[part.key] = print
            if full || known?.parts[part.key] != print { lines.append(part.text); characters += part.contextSize }
            else if let reminder = part.reminder { lines.append(reminder) }
        }
        let body = lines.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n")
        return (full ? body : opener + "\n" + body, Entry(parts: kept, turns: full ? 1 : min(known!.turns, refreshEvery) + 1), full, characters)
    }
}
