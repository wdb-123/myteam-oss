import Foundation

/// The cutoff picker counts only turns in the selected conversation. Each
/// ancestor has its own immutable, exclusive cutoff from its child.
package struct BranchTranscript: Sendable {
    package let rows: [BranchHistory.Exchange]
    package let inheritedCount: Int
    package let depth: Int
    package let incomplete: Bool
    package var localCount: Int { rows.count - inheritedCount }

    package init(local: [SavedTurn]) {
        self.init(local: local, parents: [])
    }

    fileprivate init(local: [SavedTurn], parents: [[SavedTurn]], incomplete: Bool = false) {
        self.incomplete = incomplete
        depth = parents.count + 1
        var result: [BranchHistory.Exchange] = []
        var inherited = 0
        for (index, group) in (parents + [local]).enumerated() {
            // Some older exports repeat the tail of the parent at the beginning
            // of the child. Match a contiguous boundary only, never a set of texts.
            let clean = index == parents.count ? group.map(SessionCatalog.redacted) : group
            var overlap = 0
            if !parents.isEmpty, let first = clean.first {
                for start in result.indices.suffix(clean.count) where result[start].user == first.user && result[start].reply == first.reply {
                    let count = result.count - start
                    if zip(result.suffix(count), clean).allSatisfy({ $0.user == $1.user && $0.reply == $1.reply }) {
                        overlap = count
                        break
                    }
                }
            }
            result.removeLast(overlap)
            if index == parents.count { inherited = result.count }
            for (offset, turn) in clean.enumerated() {
                result.append(.init(user: turn.user, reply: turn.reply,
                                    start: offset == 0 || group[offset].branchStart ? true : nil))
            }
        }
        rows = result
        inheritedCount = inherited
    }

    package func history(through cutoff: Int) -> BranchHistory? {
        guard (0...localCount).contains(cutoff) else { return nil }
        return BranchHistory(rows: rows.prefix(inheritedCount + cutoff))
    }
}

extension ToolHistory {
    private struct Header: Decodable {
        struct Metadata: Decodable {
            let id: String
            let forked_from_id: String?
            let forked_from_ordinal_exclusive: Int?
            let source: String?
        }
        let type: String
        let ordinal: Int?
        let payload: Metadata
    }

    /// Resolve exact IDs only. A missing link is a visible partial result,
    /// never a reason to attach an unbounded parent or another similarly named chat.
    package func codexBranch(id: String, local: [SavedTurn]) throws -> BranchTranscript {
        let talks = Dictionary(uniqueKeysWithValues: codexTalks().map { ($0.id, $0.files) })
        func header(_ url: URL, for id: String) -> Header? {
            guard let data = firstLine(url), let head = try? JSONDecoder().decode(Header.self, from: data),
                  head.type == "session_meta", head.payload.id == id, head.payload.source != "exec" else { return nil }
            return head
        }
        var parents = [[SavedTurn]](), seen = Set<String>()
        var current = id
        var limit: Int?
        var incomplete = true
        while seen.insert(current).inserted {
            try Task.checkCancellation()
            guard let parts = talks[current], let first = parts.first,
                  let head = header(first, for: current) else { break }
            if let limit {
                var files: [URL] = []
                for file in parts {
                    guard let part = header(file, for: current), part.payload.forked_from_id == head.payload.forked_from_id,
                          part.payload.forked_from_ordinal_exclusive == head.payload.forked_from_ordinal_exclusive else {
                        return BranchTranscript(local: local, parents: parents.reversed(), incomplete: true)
                    }
                    if let start = part.ordinal, start >= limit { continue }
                    files.append(file)
                }
                if !files.isEmpty {
                    guard let turns = codexPrefix(current, files: files, before: limit) else { break }
                    parents.append(turns)
                }
            }
            guard let parent = head.payload.forked_from_id else {
                incomplete = head.payload.forked_from_ordinal_exclusive != nil
                break
            }
            guard let fork = head.payload.forked_from_ordinal_exclusive, fork >= 0 else { break }
            limit = min(limit ?? fork, fork)
            current = parent
        }
        try Task.checkCancellation()
        return BranchTranscript(local: local, parents: parents.reversed(), incomplete: incomplete)
    }
}
