import Foundation

extension SecretaryRouter {
    /// The one rule for where an @ mention ends. A name is followed by whitespace or one of
    /// these marks: NSTextView and IMEs can leave a zero-width separator after a selected
    /// mention, and full-width punctuation is as valid as ASCII. Mention parsing, dispatch,
    /// local commands and the composer's candidate picker all use this set, so a name the
    /// picker offers is always a name the router accepts.
    package static let mentionEndMarks = "\u{200B}\u{FEFF}:：,，、;；"
    /// An @ starts a mention at the beginning of the text or after whitespace, a mention
    /// end mark or sentence-final punctuation. Otherwise, as in dev@host, it is part of the instruction.
    static let mentionStartMarks = mentionEndMarks + "。！？"

    static let separators = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: mentionEndMarks))

    public func mention(in text: String) -> (name: String, body: String)? {
        guard text.first == "@" || text.first == "＠" else { return nil }
        let line = text.dropFirst()
        let names = roster.map(\.title) + callNames
        let aliases = Dictionary(grouping: roster, by: { $0.shortName.lowercased() })
        let unique = aliases.values.compactMap { $0.count == 1 ? $0[0].shortName : nil }
        for name in (names + unique).sorted(by: { $0.count > $1.count }) {
            guard line.prefix(name.count).lowercased() == name.lowercased() else { continue }
            let rest = line.dropFirst(name.count)
            // Keep the same permissive rule as the UI candidate picker instead of
            // rejecting an otherwise exact name. See `mentionEndMarks`.
            guard rest.first.map({ $0.isWhitespace || Self.mentionEndMarks.contains($0) }) ?? true else { continue }
            let canonical = names.first { $0.lowercased() == name.lowercased() } ?? aliases[name.lowercased()]?.first?.title
            return (canonical ?? name, rest.trimmingCharacters(in: Self.separators))
        }
        return nil
    }

    // Use identical boundaries for autocomplete, local commands and dispatch.
    // In particular, an address like dev@host is part of the instruction.
    package static func mentionStarts(in text: String) -> [String.Index] {
        text.indices.filter { i in
            guard text[i] == "@" || text[i] == "＠" else { return false }
            if i == text.startIndex { return true }
            let before = text[text.index(before: i)]
            return before.isWhitespace || mentionStartMarks.contains(before)
        }
    }

    /// Consecutive recipients share the following instruction. Validate the
    /// entire message before returning anything, including the last recipient.
    func directed(_ text: String, starts: [String.Index]) -> RouteDecision {
        var waiting: [Role] = [], order: [Role] = [], work: [Role: [String]] = [:]
        for (start, end) in zip(starts, starts.dropFirst() + [text.endIndex]) {
            guard let match = mention(in: String(text[start..<end])),
                  let role = roster.first(where: { $0.title == match.name }) else {
                return .clarify("请核对每个 @ 姓名，姓名后加空格。需要秘书协调时请把 @秘书 放在开头。")
            }
            waiting.append(role)
            guard !match.body.isEmpty else { continue }
            for owner in waiting {
                if work[owner] == nil { order.append(owner) }
                if work[owner]?.contains(match.body) != true { work[owner, default: []].append(match.body) }
            }
            waiting.removeAll()
        }
        if let role = waiting.first { return .clarify("你希望 \(role.title) 做什么？") }
        return .dispatch(order.map { Assignment(role: $0, instruction: work[$0, default: []].joined(separator: "\n")) })
    }

    /// Replacing a recipient should not prepend a second @ or lose the task.
    public func replacingRecipient(in draft: String, with role: Role?) -> String {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        var body = text
        if let match = mention(in: text) {
            body = match.body
        } else if text.first == "@" || text.first == "＠" {
            body = text.drop(while: { !$0.isWhitespace && !":：,，".contains($0) }).trimmingCharacters(in: Self.separators)
        }
        return (role.map { "@\($0.title) " } ?? "") + body
    }
}
