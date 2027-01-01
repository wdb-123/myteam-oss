import Foundation

/// Keeps every sentence of one dictation. On macOS the speech recognizer starts
/// a fresh transcription after a pause, so a result holds only the current
/// utterance. Finished utterances are kept here; a new result replaces only the
/// utterance still being spoken.
package struct DictationTranscript: Equatable, Sendable {
    package private(set) var finished = ""
    package private(set) var current = ""
    /// The last finished utterance, in case the recognizer keeps it in later results.
    private var lastUtterance = ""

    package init() {}

    package var text: String { Self.join(finished, current) }
    package var isEmpty: Bool { text.isEmpty }

    /// `endsUtterance` is true when the recognizer reports the utterance is done
    /// (speech metadata or a final result).
    package mutating func update(_ result: String, endsUtterance: Bool) {
        var result = result
        // Some recognizers keep the finished utterance at the start of later results.
        if !lastUtterance.isEmpty, result.hasPrefix(lastUtterance) {
            result = String(result.dropFirst(lastUtterance.count)).trimmingCharacters(in: .whitespaces)
        }
        if Self.startsOver(current, with: result) {
            // No end-of-utterance signal, but the transcription was reset: keep what was said.
            commit(current)
        }
        if endsUtterance {
            commit(result)
        } else {
            current = result
        }
    }

    private mutating func commit(_ utterance: String) {
        current = ""
        guard !utterance.isEmpty else { return }
        finished = Self.join(finished, utterance)
        lastUtterance = utterance
    }

    /// Results within one utterance grow or are corrected in place, keeping its
    /// opening words. A shorter result that changes the opening begins a new one.
    static func startsOver(_ previous: String, with next: String) -> Bool {
        guard !previous.isEmpty, !next.isEmpty, next.count < previous.count else { return false }
        let shared = zip(previous, next).prefix { $0 == $1 }.count
        return shared < 2
    }

    /// Chinese runs on without a space; other text is separated by one.
    package static func join(_ head: String, _ tail: String) -> String {
        guard let last = head.last else { return tail }
        guard let first = tail.first else { return head }
        if last.isWhitespace || first.isWhitespace || last.isWide || first.isWide { return head + tail }
        return head + " " + tail
    }
}

private extension Character {
    /// CJK ideographs, kana, hangul and full-width punctuation.
    var isWide: Bool {
        unicodeScalars.contains { scalar in
            switch scalar.value {
            case 0x1100...0x11FF, 0x2E80...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFE30...0xFE4F, 0xFF00...0xFFEF: true
            default: false
            }
        }
    }
}
