import Foundation

/// A local, user-reviewed index. A transcript's folder is evidence, never a grant.
package struct FirstImport: Sendable {
    package let folders: Set<String>
    package let counts: [String: [Engine: Int]]
    package let guest: Set<String>
    package let notice: String?

    package init(roots: Set<String>, sessions: [CatalogEntry], excluded: Set<String>,
                 guest: Set<String> = [], notice: String? = nil) {
        self.guest = guest
        self.notice = notice
        folders = roots.union(guest).filter(MacProjectFiles.validRoot)
        var matches = [String: [Engine: Int]]()
        for entry in sessions where Self.eligible(entry, excluded: excluded) {
            if let path = Self.root(entry.session.folder, in: folders) {
                matches[path, default: [:]][entry.session.engine, default: 0] += 1
            }
        }
        counts = matches
    }

    static func eligible(_ entry: CatalogEntry, excluded: Set<String>) -> Bool {
        entry.owner == nil && entry.session.discoverable && !excluded.contains(entry.id)
    }

    static func root(_ path: String, in roots: Set<String>) -> String? {
        guard path.hasPrefix("/"), !path.split(separator: "/").contains(where: { $0.hasPrefix(".") }) else { return nil }
        var url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
        while url.path.count > 1 {
            if roots.contains(url.path) { return url.path }
            url.deleteLastPathComponent()
        }
        return nil
    }

    package struct Note: Sendable {
        let project, text: String
        let session: String?
        let date: Date
        let engine: Engine
        let source: String
    }

    // Never copy tool output, system prompts or whole transcripts into the model context.
    static func excerpt(_ text: String) -> String? {
        guard !TeamResource.sensitive(text), !SessionCatalog.holdsSecret(text) else { return nil }
        let line = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !line.isEmpty else { return nil }
        return String(line.prefix(340))
    }

    package static func notes(database: TeamDatabase, projects: Set<String>, excluded: Set<String>) throws -> [Note] {
        var notes: [Note] = []
        for entry in try database.catalog() where eligible(entry, excluded: excluded) {
            try Task.checkCancellation()
            let item = entry.session
            guard let root = root(item.folder, in: projects), let key = item.latestAnswerKey,
                  let reply = try database.importAnswer(session: item.id, key: key),
                  let text = excerpt(reply) else { continue }
            notes.append(Note(project: root, text: text, session: item.id, date: item.changed,
                              engine: item.engine, source: "项目导入 · \(item.engine.rawValue) · 回复"))
        }
        for root in projects {
            for (name, engine) in [("AGENTS.md", Engine.codex), ("CLAUDE.md", .claude), (".cursorrules", .cursor)] {
                let url = URL(fileURLWithPath: root).appendingPathComponent(name)
                guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey,.fileSizeKey,.contentModificationDateKey,.isUbiquitousItemKey]),
                      info.isRegularFile == true, info.isUbiquitousItem != true, (info.fileSize ?? Int.max) <= 128 * 1024,
                      url.resolvingSymlinksInPath().path == url.path, let body = try? String(contentsOf: url, encoding: .utf8),
                      let text = excerpt(body) else { continue }
                notes.append(Note(project: root, text: text, session: nil, date: info.contentModificationDate ?? Date(),
                                  engine: engine, source: "项目导入 · \(name)"))
            }
        }
        return notes.sorted { $0.date < $1.date }
    }

    package static func candidate(project: String?, available: [Engine]) -> EmployeeForm {
        var form = EmployeeForm()
        form.name = "CTO-耿鬼"
        form.avatar = EmployeeAvatar.gengar
        form.unit = .engineering
        form.job = "负责技术架构、软件开发、代码审查和研发协作。接手工作时先核对项目记忆、原始记录和实际文件。"
        form.words = "开发，架构，代码，技术，编程"
        let tools = [Engine.codex, .claude, .cursor].filter(available.contains)
        form.engine = tools.first ?? .codex
        form.directory = project
        form.backups = tools.dropFirst().map { BackupEngine(engine: $0, write: true) }
        return form
    }
}

extension TeamDatabase {
    // Match the final answer explicitly, even if the latest exchange is still running.
    fileprivate func importAnswer(session: String, key: String) throws -> String? {
        try first("SELECT reply FROM tool_turns WHERE session=? AND key=? LIMIT 1", [session,key])
    }
}

extension Workspace {
    package var starterRoster: Bool {
        live && employees.count == 1 && employees.first?.title == "HR-大黄" && secretary.title == "秘书-菊草叶"
    }

    @discardableResult package mutating func importNotes(_ notes: [FirstImport.Note], excluded: Set<String>) -> Int {
        guard live else { return 0 }
        var existing = Set(memories.filter { $0.kind == .reference }.map { TeamResource.Key(project: $0.project, text: $0.text) })
        let before = memories.count
        for note in notes where note.session.map({ !excluded.contains($0) }) ?? true {
            guard existing.insert(.init(project: note.project, text: note.text)).inserted else { continue }
            memories.append(ProjectMemory(seq: (memories.last?.seq ?? 0) + 1, project: note.project, kind: .reference,
                text: note.text, employeeID: "", employee: "秘书整理", engine: note.engine, thread: nil, run: nil,
                created: note.date, readers: [ProjectMemory.everyone],
                detail: .init(source: note.source, session: note.session, direct: note.session != nil)))
        }
        return memories.count - before
    }
}
