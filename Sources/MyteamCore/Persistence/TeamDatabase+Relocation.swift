import Foundation
import MyteamSQLite

extension TeamDatabase {
    /// Points every record at the projects' new folders. Only whole paths are replaced, never the start of a longer name.
    func relocate(_ map: [String: String]) throws {
        func escaped(_ path: String) -> String { path.replacingOccurrences(of: "/", with: "\\/") }
        var targets = map.filter { $0.key != $0.value }
        guard !targets.isEmpty else { return }
        for (old, new) in targets { targets[escaped(old)] = escaped(new) }
        let choices = targets.keys.sorted { $0.count > $1.count }.map(NSRegularExpression.escapedPattern(for:)).joined(separator: "|")
        let pattern = try NSRegularExpression(pattern: "(?:\(choices))(?=[/\"\\\\\\n]|$)")
        var tables: [String] = []
        try sql("SELECT name FROM sqlite_master WHERE type='table' AND name NOT LIKE 'sqlite_%' AND name NOT IN ('chat_files','moved_conversations')") { tables.append($0[0] ?? "") }
        try transaction {
            for table in tables {
                var columns: [String] = []
                try sql("PRAGMA table_info(\(table))") { r in if r[2] == "TEXT" { columns.append(r[1] ?? "") } }
                for column in columns {
                    var changes: [(String, String)] = []
                    try sql("SELECT rowid,\(column) FROM \(table) WHERE \(column) IS NOT NULL") { r in
                        guard let id = r[0], let text = r[1] else { return }
                        let result = NSMutableString(string: text)
                        for match in pattern.matches(in: text, range: NSRange(location: 0, length: result.length)).reversed() {
                            result.replaceCharacters(in: match.range, with: targets[result.substring(with: match.range)] ?? "")
                        }
                        if result as String != text { changes.append((id, result as String)) }
                    }
                    for (id, text) in changes { try sql("UPDATE \(table) SET \(column)=? WHERE rowid=?", [text, id]) }
                }
            }
        }
    }
}
