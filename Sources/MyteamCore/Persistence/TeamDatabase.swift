import Foundation
import MyteamSQLite

/// One archive per workbench. The connection's recursive lock protects both
/// SQL operations and the revision/snapshot pair used to reject stale writes.
public final class TeamDatabase: @unchecked Sendable {
    public let file: URL
    private let connection: SQLiteConnection
    private var revision = -1
    private var prior = Archive()
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    public init(url: URL) throws {
        file = url
        connection = try SQLiteConnection(url: url, failure: ClientError.init)
        try connection.prepareTeamSchema()
    }

    func transaction(_ work: () throws -> Void) throws {
        try connection.transaction(work)
    }

    func sql(_ query: String, _ args: [String?] = [], row: (([String?]) throws -> Void)? = nil) throws {
        try connection.sql(query, args, row: row)
    }

    func first(_ query: String, _ args: [String?] = []) throws -> String? {
        try connection.first(query, args)
    }

    func json(_ value: some Encodable) throws -> String {
        String(decoding: try encoder.encode(value), as: UTF8.self)
    }
    func decode<T: Decodable>(_ text: String?) throws -> T {
        try decoder.decode(T.self, from: Data((text ?? "").utf8))
    }
    /// Says the library was filled from the chat once, even when nothing was found or everything was removed.
    static let papersFilled = "filled"
    private struct Queue: Codable {
        let current: Run?
        let pending: [Run]
        let retry: Assignment?
        let syncedTurn: String?
        let readMemory: Int?
        let owedMemory: [Int]?
        let freshStart: [String: Int]?
        let preferredModelID: String?
        let pendingSwitch: PendingSwitch?
    }
    private func seconds(_ date: Date?) -> String? { date.map { String($0.timeIntervalSince1970) } }
    private func date(_ text: String?) -> Date? { text.flatMap(Double.init).map(Date.init(timeIntervalSince1970:)) }

    public func load(legacy: URL? = nil, starterTeam: Bool = false) throws -> Archive {
        try connection.locked { try loadLocked(legacy: legacy, starterTeam: starterTeam) }
    }

    private func loadLocked(legacy: URL? = nil, starterTeam: Bool = false) throws -> Archive {
        var state = Archive()
        var loaded = -1
        try transaction {
            try sql("SELECT revision,live,draft,demo_draft,selected_history,demo FROM settings WHERE id=1") { r in
                guard let rev = Int(r[0] ?? ""), rev >= 0 else { throw CocoaError(.fileReadCorruptFile) }
                loaded = rev
                state.live = r[1] == "1"
                state.projectDraft = r[2] ?? ""
                state.demoDraft = r[3] ?? ""
                state.selectedHistory = r[4].flatMap(UUID.init(uuidString:))
                state.demo = try self.decode(r[5])
                guard !state.demo.live, Set(state.demo.roles.keys) == Set(Role.allCases) else { throw CocoaError(.fileReadCorruptFile) }
            }
            if let refs = try first("SELECT refs FROM chat_draft WHERE id=1") {
                state.projectAttachments = try decode(refs)
            }
            if let refs = try first("SELECT refs FROM conversation_draft WHERE id=1") {
                state.projectReferences = try decode(refs)
            }
            state.projectRecipientID = try first("SELECT member FROM chat_recipient WHERE id=1")
            try sql("SELECT period,data FROM operating_months") { row in
                guard let period = row[0] else { throw CocoaError(.fileReadCorruptFile) }
                if state.operations == nil { state.operations = [:] }
                state.operations?[period] = try self.decode(row[1])
            }
            try sql("SELECT data FROM customers ORDER BY position") { row in
                if state.customers == nil { state.customers = [] }
                state.customers?.append(try self.decode(row[0]))
            }
            try sql("SELECT id,data FROM papers ORDER BY position") { row in
                if state.papers == nil { state.papers = [] }
                if row[0] != Self.papersFilled { state.papers?.append(try self.decode(row[1])) }
            }
            try sql("SELECT data FROM business_records WHERE id=1") { row in state.business = try self.decode(row[0]) }
            var shelf = CapabilityShelf()
            try sql("SELECT id,version,body,author_id,created FROM capability_versions ORDER BY rowid") { row in
                guard let id = row[0], let number = row[1].flatMap({ Int($0) }), let text = row[2], let created = row[4].flatMap({ Double($0) }) else { throw ClientError("能力记录损坏。") }
                shelf.versions.append(CapabilityVersion(module: id, number: number, text: text, authorID: row[3], created: Date(timeIntervalSince1970: created)))
            }
            try sql("SELECT id,version FROM active_capabilities") { row in
                if let id = row[0], let number = row[1].flatMap({ Int($0) }) { shelf.active[id] = number }
            }
            if !shelf.versions.isEmpty { state.shelf = shelf }
            try sql("SELECT item,choice FROM brief_choices") { row in
                guard let item = row[0], let choice = row[1] else { throw CocoaError(.fileReadCorruptFile) }
                if state.briefChoices == nil { state.briefChoices = [:] }
                state.briefChoices?[item] = choice
            }
            try sql("SELECT name,avatar FROM secretary_profile WHERE id=1") { row in
                guard let name = row[0], let avatar = row[1].flatMap({ Int($0) }) else { return }
                // A picture from a newer version must not lock the team out.
                state.projects.secretary = try Role.secretary(named: name, avatar: EmployeeAvatar.supports(avatar) ? avatar : Role.secretary.index)
            }
            var byID: [String:Role] = [:]
            try sql("""
                SELECT id,name,job,keywords,COALESCE(avatar_id,avatar),position,cached,engine,directory,thread,source,queue,
                       w.employee_id IS NOT NULL, u.unit
                FROM employees LEFT JOIN employee_avatars a ON a.employee_id = employees.id
                LEFT JOIN employee_units u ON u.employee_id = employees.id
                LEFT JOIN employee_write_access w ON w.employee_id = employees.id AND w.project = directory AND w.tool = engine
                """) { r in
                guard let id = r[0], let name = r[1], let job = r[2], let avatar = Int(r[4] ?? ""),
                      EmployeeAvatar.supports(avatar),
                      let position = Int(r[5] ?? ""), let engine = Engine(rawValue: r[7] ?? "") else { throw CocoaError(.fileReadCorruptFile) }
                let employee = Role(id, name, job, try self.decode(r[3]), avatar, unit:r[13].flatMap(Department.init(rawValue:)))
                var value = RoleState()
                value.position = position
                value.cached = r[6] == "1"
                value.engine = engine
                value.directory = r[8]
                value.access = r[12] == "1" ? .workspaceWrite : .readOnly
                value.thread = r[9].flatMap(UUID.init(uuidString:))
                value.linkedSource = r[10].flatMap(UUID.init(uuidString:))
                let queue: Queue = try self.decode(r[11])
                value.current = queue.current
                value.pending = queue.pending
                value.retry = queue.retry
                value.syncedTurn = queue.syncedTurn
                value.readMemory = queue.readMemory
                value.owedMemory = queue.owedMemory
                value.freshStart = queue.freshStart
                value.preferredModelID = queue.preferredModelID
                value.pendingSwitch = queue.pendingSwitch
                byID[id] = employee
                state.projects.roles[employee] = value
            }
            try sql("SELECT employee_id,body FROM employee_handbooks") { r in
                guard let employee = byID[r[0] ?? ""] else { throw CocoaError(.fileReadCorruptFile) }
                state.projects.roles[employee]?.handbook = r[1]
            }
            try sql("SELECT employee_id,body FROM employee_lessons") { r in
                guard let employee = byID[r[0] ?? ""] else { throw CocoaError(.fileReadCorruptFile) }
                let lessons: [EmployeeLesson] = try self.decode(r[1])
                state.projects.roles[employee]?.lessons = lessons.isEmpty ? nil : lessons
            }
            try sql("SELECT employee_id,lead_id FROM employee_leads") { r in
                guard let employee = byID[r[0] ?? ""], let lead = r[1], byID[lead] != nil else { throw CocoaError(.fileReadCorruptFile) }
                state.projects.roles[employee]?.lead = lead
            }
            try sql("SELECT employee_id,message FROM employee_history ORDER BY employee_id,seq") { r in
                guard let employee = byID[r[0] ?? ""], let message = r[1] else { throw CocoaError(.fileReadCorruptFile) }
                state.projects.roles[employee]?.history.append(message)
            }
            try sql("""
                SELECT s.employee_id,s.tool,s.project,thread,source,synced_turn,read_memory,o.seqs FROM employee_sessions s
                LEFT JOIN owed_memories o ON o.employee_id=s.employee_id AND o.tool=s.tool AND o.project=s.project ORDER BY s.rowid
                """) { r in
                guard let employee = byID[r[0] ?? ""], let engine = Engine(rawValue: r[1] ?? ""), let project = r[2] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                state.projects.roles[employee]?.sessions.append(ParkedSession(
                    engine: engine, directory: project, thread: r[3].flatMap(UUID.init(uuidString:)),
                    source: r[4].flatMap(UUID.init(uuidString:)), syncedTurn: r[5], readMemory: r[6].flatMap { Int($0) },
                    owedMemory: try r[7].map { try self.decode($0) }))
            }
            try sql("SELECT employee_id,tool,project,writes FROM employee_backups ORDER BY employee_id,position") { r in
                guard let employee = byID[r[0] ?? ""], let engine = Engine(rawValue: r[1] ?? "") else { throw CocoaError(.fileReadCorruptFile) }
                let granted = r[3] == "1" && r[2] != nil && r[2] == state.projects.roles[employee]?.directory
                state.projects.roles[employee]?.backups.append(BackupEngine(engine: engine, write: granted))
            }
            try sql("SELECT id,employee_id,employee,project,question,options,created,status,answer FROM member_decisions ORDER BY seq") { r in
                guard let id = r[0].flatMap(UUID.init(uuidString:)), let owner = r[1], let name = r[2], let project = r[3], let question = r[4],
                      let created = self.date(r[6]), let status = Decision.Status(rawValue: r[7] ?? "") else { throw CocoaError(.fileReadCorruptFile) }
                state.projects.decisions.append(Decision(id: id, employeeID: owner, employee: name, project: project, question: question,
                    options: try self.decode(r[5]), created: created, status: status, answer: r[8]))
            }
            var ledger = TokenArchive()
            try sql("""
                SELECT id,message_id,employee_id,employee,duty,tool,model,activity,created,
                       input_tokens,cached_tokens,output_tokens,failed FROM token_receipts ORDER BY rowid
                """) { row in ledger.append(try TokenReceipt(columns: row)) }
            if !ledger.rows.isEmpty { state.tokenArchive = ledger }
            try sql("SELECT id,employee_id,employee,tool,project,thread,started,finished,outcome,instruction,files,reason FROM agent_runs ORDER BY seq") { r in
                guard let id = r[0].flatMap(UUID.init(uuidString:)), let owner = r[1], let name = r[2],
                      let engine = Engine(rawValue: r[3] ?? ""), let project = r[4], let finished = self.date(r[7]),
                      let outcome = RunRecord.Outcome(rawValue: r[8] ?? ""), let task = r[9] else { throw CocoaError(.fileReadCorruptFile) }
                state.projects.runs.append(RunRecord(id: id, employeeID: owner, employee: name, engine: engine, directory: project,
                    thread: r[5].flatMap(UUID.init(uuidString:)), started: self.date(r[6]), finished: finished, outcome: outcome,
                    instruction: task, files: try r[10].map { try self.decode($0) }, reason: r[11].flatMap(StopCause.init(rawValue:))))
            }
            try sql("SELECT seq,project,kind,body,employee_id,employee,tool,thread,run_id,created,hidden,pending,detail FROM project_memories ORDER BY seq") { r in
                // Company knowledge and conversation extracts have neither a writer nor a run.
                guard let seq = Int(r[0] ?? ""), let project = r[1], let kind = ProjectMemory.Kind(rawValue: r[2] ?? ""), let text = r[3],
                      let name = r[5], let engine = Engine(rawValue: r[6] ?? ""), r[8] == nil || UUID(uuidString: r[8]!) != nil,
                      let created = self.date(r[9]) else { throw CocoaError(.fileReadCorruptFile) }
                state.projects.memories.append(ProjectMemory(seq: seq, project: project, kind: kind, text: text, employeeID: r[4] ?? "",
                    employee: name, engine: engine, thread: r[7].flatMap(UUID.init(uuidString:)), run: r[8].flatMap(UUID.init(uuidString:)),
                    created: created, hidden: r[10] == "1", pending: r[11] == "1", detail: try r[12].map { try self.decode($0) } ?? MemoryDetail()))
            }
            try sql("SELECT seq,project,kind,body,tool,created,hidden,id FROM outside_memories WHERE seq IS NOT NULL") { r in
                guard let seq = Int(r[0] ?? ""), let note = try self.note(r) else { throw CocoaError(.fileReadCorruptFile) }
                state.projects.memories.append(ProjectMemory(seq: seq, project: note.project, kind: note.kind, text: note.text, employeeID: "",
                    employee: "直接对话", engine: note.engine, thread: nil, run: nil, created: note.created, outside: note.id, hidden: r[6] == "1"))
            }
            state.projects.memories.sort { $0.seq < $1.seq }
            var places: [Int: Int] = [:]
            for (i, item) in state.projects.memories.enumerated() { places[item.seq] = i }
            try sql("SELECT seq,readers,retired FROM memory_marks") { r in
                guard let i = Int(r[0] ?? "").flatMap({ places[$0] }) else { throw CocoaError(.fileReadCorruptFile) }
                state.projects.memories[i].readers = try self.decode(r[1])
                state.projects.memories[i].retired = r[2] == "1"
            }
            try sql("SELECT body FROM group_events ORDER BY seq") { r in state.projects.events.append(try self.decode(r[0])) }
            try sql("SELECT id,employee_id,filename,title,body FROM artifacts ORDER BY seq") { r in
                guard let id = r[0], let owner = byID[r[1] ?? ""], let file = r[2], let title = r[3], let body = r[4] else {
                    throw CocoaError(.fileReadCorruptFile)
                }
                state.projects.artifacts.append(.init(id:id, role:owner, filename:file, title:title, body:body))
            }
        }
        if loaded >= 0 { try transaction { try index(state.projects.events, of: state.projects) } }
        revision = loaded
        prior = state
        if loaded < 0 {
            guard state.projects.roles.isEmpty && state.projects.events.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
            if let legacy, FileManager.default.fileExists(atPath: legacy.path) { state = try Archive.load(from: legacy) }
            else {
                state.live = true
                // Seed only the first saved revision. Empty after deletion is still an existing team.
                if starterTeam {
                    try state.projects.nameSecretary("秘书-菊草叶", avatar: EmployeeAvatar.chikorita)
                    var hr = EmployeeForm()
                    hr.name = "HR-大黄"
                    hr.job = "招聘 AI 员工，按目标组建团队，明确分工并提交候选人供你确认。"
                    hr.unit = .hr
                    hr.words = "招聘，招人，组建团队"
                    hr.avatar = 1
                    try state.projects.upsert(hr)
                }
            }
            try save(state)
        } else {
            let interrupted = [state.demo, state.projects].contains { $0.roles.values.contains { $0.current != nil } }
            state.demo.recover()
            state.projects.recover()
            if interrupted { try save(state) }
        }
        return state
    }

    /// Columns: anything, project, kind, body, tool, created, anything, id.
    private func note(_ r: [String?]) throws -> OutsideNote? {
        guard let project = r[1], let kind = ProjectMemory.Kind(rawValue: r[2] ?? ""), let text = r[3], let engine = Engine(rawValue: r[4] ?? ""),
              let created = date(r[5]), let id = Int(r[7] ?? "") else { return nil }
        return OutsideNote(id: id, project: project, kind: kind, text: text, engine: engine, created: created)
    }

    /// Notes left by directly opened tools since the last time.
    public func inbox() throws -> [OutsideNote] {
        var notes: [OutsideNote] = []
        try sql("SELECT 0,project,kind,body,tool,created,0,id FROM outside_memories WHERE seq IS NULL ORDER BY id") { r in
            if let note = try self.note(r) { notes.append(note) }
        }
        return notes
    }

    /// VACUUM INTO captures a consistent snapshot including committed WAL pages.
    public func backup(to destination: URL) throws {
        try connection.locked { try backupLocked(to: destination) }
    }

    private func backupLocked(to destination: URL) throws {
        let fm = FileManager.default
        guard revision >= 0, !fm.fileExists(atPath: destination.path) else {
            throw ClientError("请选择一个新的备份文件名，避免覆盖已有数据。")
        }
        let folder = destination.deletingLastPathComponent().appendingPathComponent(".myteam-\(UUID())")
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions:0o700])
        defer { try? fm.removeItem(at: folder) }
        let tmp = folder.appendingPathComponent("snapshot.sqlite3")
        try sql("VACUUM INTO ?", [tmp.path])
        try fm.setAttributes([.posixPermissions:0o600], ofItemAtPath: tmp.path)
        try fm.moveItem(at: tmp, to: destination)
    }

    public func file(_ item: ChatAttachment) throws -> ChatFile {
        guard let value = try first("SELECT payload FROM chat_files WHERE id=?", [item.id.uuidString]),
              let data = Data(base64Encoded: value) else { throw ClientError("找不到附件，请重新添加。") }
        return try ChatFile(ref: item, bytes: data)
    }

    public func save(_ state: Archive, adding files: [ChatFile] = []) throws {
        try connection.locked { try saveLocked(state, adding: files) }
    }

    private func saveLocked(_ state: Archive, adding files: [ChatFile] = []) throws {
        let project = state.projects
        let old = prior.projects
        let receipts = state.tokenArchive?.rows ?? []
        let savedCount = prior.tokenArchive?.rows.count ?? 0
        guard savedCount <= receipts.count,
              savedCount == 0 || receipts[savedCount-1].id == prior.tokenArchive?.rows.last?.id,
              project.live, !state.demo.live, Set(old.roles.keys).isSubset(of: project.roles.keys),
              old.events.count <= project.events.count, old.artifacts.count <= project.artifacts.count,
              old.runs.count <= project.runs.count, old.memories.count <= project.memories.count,
              old.decisions.count <= project.decisions.count else {
            throw ClientError("检测到记录缺失，拒绝覆盖。")
        }
        try transaction {
            guard try first("SELECT revision FROM settings WHERE id=1") == (revision < 0 ? nil : String(revision)) else {
                throw ClientError("另一窗口已更新数据，请重新打开工作台。")
            }
            try sql("""
                INSERT INTO settings VALUES(1,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET
                revision=excluded.revision,live=excluded.live,draft=excluded.draft,demo_draft=excluded.demo_draft,
                selected_history=excluded.selected_history,demo=excluded.demo
                """, [String(revision+1), state.live ? "1":"0",state.projectDraft,state.demoDraft,
                      state.selectedHistory?.uuidString,try json(state.demo)])
            let draft = state.projectAttachments ?? []
            if state.projectReferences != prior.projectReferences {
                try sql("INSERT OR REPLACE INTO conversation_draft VALUES(1,?)", [try json(state.projectReferences ?? [])])
            }
            if state.projectRecipientID != prior.projectRecipientID {
                if let id = state.projectRecipientID {
                    try sql("INSERT OR REPLACE INTO chat_recipient VALUES(1,?)",[id])
                } else {
                    try sql("DELETE FROM chat_recipient WHERE id=1")
                }
            }
            if !files.isEmpty || draft != (prior.projectAttachments ?? []) {
                try ChatAttachment.validate(draft)
                // Every file handed in is stored, not only the composer's: a phone's picture goes straight
                // into the message it sends, and the message below must find its bytes.
                for file in files {
                    try sql("INSERT OR IGNORE INTO chat_files VALUES(?,?,0)", [file.ref.id.uuidString, file.bytes.base64EncodedString()])
                }
                for item in draft where !(prior.projectAttachments ?? []).contains(item) {
                    _ = try file(item)
                }
                try sql("INSERT OR REPLACE INTO chat_draft VALUES(1,?)", [try json(draft)])
            }
            if project.secretary.title != old.secretary.title || project.secretary.index != old.secretary.index {
                try sql("INSERT OR REPLACE INTO secretary_profile VALUES(1,?,?)", [project.secretary.title, String(project.secretary.index)])
            }
            for (employee, value) in project.roles {
                guard EmployeeAvatar.supports(employee.index) else { throw ClientError("无法保存未知头像。") }
                let robot = EmployeeAvatar.robots.contains(employee.index)
                let queue = Queue(current:value.current,pending:value.pending,retry:value.retry,syncedTurn:value.syncedTurn,readMemory:value.readMemory,owedMemory:value.owedMemory,freshStart:value.freshStart,
                                  preferredModelID:value.preferredModelID, pendingSwitch:value.pendingSwitch)
                try sql("""
                    INSERT INTO employees VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?) ON CONFLICT(id) DO UPDATE SET
                    name=excluded.name,name_key=excluded.name_key,job=excluded.job,keywords=excluded.keywords,
                    avatar=excluded.avatar,position=excluded.position,cached=excluded.cached,engine=excluded.engine,
                    directory=excluded.directory,thread=excluded.thread,source=excluded.source,queue=excluded.queue
                    """, [employee.id, employee.title, employee.title.lowercased(), employee.responsibility,
                          try json(employee.keywords),String(robot ? employee.index : 0),String(value.position ?? employee.index),
                          value.isCached ? "1":"0",value.engine.rawValue,value.directory,value.thread?.uuidString,
                          value.linkedSource?.uuidString,try json(queue)])
                if value.handbook != old.roles[employee]?.handbook {
                    if let body = value.handbook { try sql("INSERT OR REPLACE INTO employee_handbooks VALUES(?,?)", [employee.id, body]) }
                    else { try sql("DELETE FROM employee_handbooks WHERE employee_id=?", [employee.id]) }
                }
                if value.lessons != old.roles[employee]?.lessons {
                    if let lessons = value.lessons { try sql("INSERT OR REPLACE INTO employee_lessons VALUES(?,?)", [employee.id, try json(lessons)]) }
                    else { try sql("DELETE FROM employee_lessons WHERE employee_id=?", [employee.id]) }
                }
                if value.sessions != old.roles[employee]?.sessions ?? [] {
                    try sql("DELETE FROM employee_sessions WHERE employee_id=?", [employee.id])
                    try sql("DELETE FROM owed_memories WHERE employee_id=?", [employee.id])
                    for item in value.sessions {
                        try sql("INSERT INTO employee_sessions VALUES(?,?,?,?,?,?,?)",
                                [employee.id,item.engine.rawValue,item.directory,item.thread?.uuidString,item.source?.uuidString,
                                 item.syncedTurn,item.readMemory.map { String($0) }])
                        if let owed = item.owedMemory { try sql("INSERT INTO owed_memories VALUES(?,?,?,?)",[employee.id,item.engine.rawValue,item.directory,try json(owed)]) }
                    }
                }
                if value.backups != old.roles[employee]?.backups ?? [] || value.directory != old.roles[employee]?.directory {
                    try sql("DELETE FROM employee_backups WHERE employee_id=?", [employee.id])
                    for (position,item) in value.backups.enumerated() {
                        try sql("INSERT INTO employee_backups VALUES(?,?,?,?,?)",
                                [employee.id,String(position),item.engine.rawValue,value.directory,item.write ? "1":"0"])
                    }
                }
                if let unit = employee.unit {
                    try sql("INSERT OR REPLACE INTO employee_units VALUES(?,?)",[employee.id,unit.rawValue])
                } else {
                    try sql("DELETE FROM employee_units WHERE employee_id=?", [employee.id])
                }
                if value.access == .workspaceWrite, let directory = value.directory {
                    try sql("""
                        INSERT INTO employee_write_access(employee_id,project,tool) VALUES(?,?,?)
                        ON CONFLICT(employee_id) DO UPDATE SET project=excluded.project,tool=excluded.tool
                        """, [employee.id, directory, value.engine.rawValue])
                } else {
                    try sql("DELETE FROM employee_write_access WHERE employee_id=?", [employee.id])
                }
                if robot {
                    try sql("DELETE FROM employee_avatars WHERE employee_id=?", [employee.id])
                } else {
                    try sql("""
                        INSERT INTO employee_avatars(employee_id,avatar_id) VALUES(?,?)
                        ON CONFLICT(employee_id) DO UPDATE SET avatar_id=excluded.avatar_id
                        """, [employee.id, String(employee.index)])
                }
                let count = old.roles[employee]?.history.count ?? 0
                guard count <= value.history.count else { throw ClientError("检测到个人历史缺失，拒绝覆盖。") }
                for i in count..<value.history.count {
                    try sql("INSERT INTO employee_history VALUES(?,?,?)",[employee.id,String(i),value.history[i]])
                }
            }
            // After all members, so that both ends exist and nobody is still somebody's lead by mistake.
            let moved = project.roles.filter { $0.value.lead != old.roles[$0.key]?.lead }
            for employee in moved.keys { try sql("DELETE FROM employee_leads WHERE employee_id=?", [employee.id]) }
            for (employee, value) in moved { if let lead = value.lead { try sql("INSERT INTO employee_leads VALUES(?,?)", [employee.id, lead]) } }
            for row in receipts.dropFirst(savedCount) {
                try sql("""
                    INSERT INTO token_receipts(id,message_id,employee_id,employee,duty,tool,model,activity,created,
                                              input_tokens,cached_tokens,output_tokens,failed) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)
                    """, [row.id.uuidString, row.message.uuidString, row.employee, row.name, row.duty, row.engine.rawValue,
                          row.model, row.activity, seconds(row.date), row.usage.map { String($0.input) },
                          row.usage?.cached.map(String.init), row.usage.map { String($0.output) }, row.failed ? "1" : "0"])
            }
            for i in old.runs.count..<project.runs.count {
                let run = project.runs[i]
                try sql("INSERT INTO agent_runs(seq,id,employee_id,employee,tool,project,thread,started,finished,outcome,instruction,files,reason) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                        [String(i),run.id.uuidString,run.employeeID,run.employee,run.engine.rawValue,run.directory,run.thread?.uuidString,
                         seconds(run.started),seconds(run.finished),run.outcome.rawValue,run.instruction,try run.files.map { try json($0) },
                         run.reason?.rawValue])
            }
            for (i,item) in project.decisions.enumerated() {
                if i >= old.decisions.count {
                    try sql("INSERT INTO member_decisions VALUES(?,?,?,?,?,?,?,?,?,?)",
                            [String(i),item.id.uuidString,item.employeeID,item.employee,item.project,item.question,try json(item.options),
                             seconds(item.created),item.status.rawValue,item.answer])
                } else if item != old.decisions[i] {
                    try sql("UPDATE member_decisions SET status=?,answer=? WHERE id=?",[item.status.rawValue,item.answer,item.id.uuidString])
                }
            }
            for (i,memory) in project.memories.enumerated() {
                let detail = memory.detail.isEmpty ? nil : try json(memory.detail)
                if i >= old.memories.count, let id = memory.outside {
                    try sql("UPDATE outside_memories SET seq=?,hidden=? WHERE id=? AND seq IS NULL",[String(memory.seq),memory.hidden ? "1":"0",String(id)])
                } else if i >= old.memories.count {
                    try sql("INSERT INTO project_memories VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)",
                            [String(memory.seq),memory.project,memory.kind.rawValue,memory.text,memory.employeeID.isEmpty ? nil : memory.employeeID,memory.employee,
                             memory.engine.rawValue,memory.thread?.uuidString,memory.run?.uuidString,seconds(memory.created),memory.hidden ? "1":"0",
                             memory.pending ? "1":"0",detail])
                } else if memory.outside != nil, memory.hidden != old.memories[i].hidden || memory.text != old.memories[i].text {
                    try sql("UPDATE outside_memories SET hidden=?,body=? WHERE seq=?",[memory.hidden ? "1":"0",memory.text,String(memory.seq)])
                } else if memory.hidden != old.memories[i].hidden || memory.text != old.memories[i].text || memory.pending != old.memories[i].pending
                            || memory.detail != old.memories[i].detail {
                    try sql("UPDATE project_memories SET hidden=?,body=?,pending=?,detail=? WHERE seq=?",
                            [memory.hidden ? "1":"0",memory.text,memory.pending ? "1":"0",detail,String(memory.seq)])
                }
                let before = i < old.memories.count ? old.memories[i] : nil
                if memory.readers != before?.readers ?? [] || memory.retired != before?.retired ?? false {
                    try sql("INSERT OR REPLACE INTO memory_marks VALUES(?,?,?)",[String(memory.seq),try json(memory.readers),memory.retired ? "1":"0"])
                }
            }
            for (key,month) in state.operations ?? [:] where prior.operations?[key] != month {
                try month.validate()
                try sql("INSERT OR REPLACE INTO operating_months VALUES(?,?)",[key,try json(month)])
            }
            let customers = state.customers ?? []
            if customers != prior.customers ?? [] {
                try customers.forEach { try $0.validate() }
                for gone in prior.customers ?? [] where !customers.contains(where: { $0.id == gone.id }) {
                    try sql("DELETE FROM customers WHERE id=?",[gone.id.uuidString])
                }
                for (i,item) in customers.enumerated() {
                    try sql("INSERT OR REPLACE INTO customers VALUES(?,?,?)",[item.id.uuidString,String(i),try json(item)])
                }
            }
            if let papers = state.papers, papers != prior.papers {
                try papers.forEach { try $0.validate() }
                for gone in prior.papers ?? [] where !papers.contains(where: { $0.id == gone.id }) {
                    try sql("DELETE FROM papers WHERE id=?",[gone.id.uuidString])
                }
                try sql("INSERT OR REPLACE INTO papers VALUES(?,?,?)",[Self.papersFilled,"-1","{}"])
                for (i,item) in papers.enumerated() where i >= (prior.papers ?? []).count || prior.papers?[i] != item {
                    try sql("INSERT OR REPLACE INTO papers VALUES(?,?,?)",[item.id.uuidString,String(i),try json(item)])
                }
            }
            if let business = state.business, business != prior.business {
                try business.validate()
                // Like group dispatch, claim files in the same transaction that clears the draft.
                let previousCount = prior.business?.secretaryTurns?.count ?? 0
                for turn in (business.secretaryTurns ?? []).dropFirst(previousCount) {
                    let items = turn.attachments ?? []
                    try ChatAttachment.validate(items)
                    for item in items {
                        _ = try file(item)
                        try sql("UPDATE chat_files SET sent=1 WHERE id=?", [item.id.uuidString])
                    }
                }
                try sql("INSERT OR REPLACE INTO business_records VALUES(1,?)",[try json(business)])
            }
            if let shelf = state.shelf, shelf != prior.shelf {
                let known = prior.shelf?.versions.count ?? 0
                guard known <= shelf.versions.count else { throw ClientError("检测到能力记录缺失，拒绝覆盖。") }
                for item in shelf.versions[known...] {
                    try sql("INSERT INTO capability_versions VALUES(?,?,?,?,?)",[item.module,String(item.number),item.text,item.authorID,seconds(item.created)])
                }
                try sql("DELETE FROM active_capabilities")
                for (id,number) in shelf.active { try sql("INSERT INTO active_capabilities VALUES(?,?)",[id,String(number)]) }
            }
            for (item,choice) in state.briefChoices ?? [:] where prior.briefChoices?[item] != choice {
                try sql("INSERT OR REPLACE INTO brief_choices VALUES(?,?)",[item,choice])
            }
            for i in old.events.count..<project.events.count {
                let event = project.events[i]
                let sent: [ChatAttachment]
                if case .dispatch(let tasks) = event.kind {
                    sent = tasks.flatMap { $0.attachments ?? [] }
                } else { sent = event.secretaryFiles ?? [] }
                for item in sent {
                    _ = try file(item)
                    try sql("UPDATE chat_files SET sent=1 WHERE id=?", [item.id.uuidString])
                }
                try sql("INSERT INTO group_events VALUES(?,?,?)",[String(i),event.id.uuidString,try json(event)])
            }
            try index(project.events, of: project)
            for item in prior.projectAttachments ?? [] where !draft.contains(item) {
                try sql("DELETE FROM chat_files WHERE id=? AND sent=0", [item.id.uuidString])
            }
            for i in old.artifacts.count..<project.artifacts.count {
                let file = project.artifacts[i]
                try sql("INSERT INTO artifacts VALUES(?,?,?,?,?,?)",[String(i),file.id,file.role.id,file.filename,file.title,file.body])
            }
        }
        revision += 1
        prior = state
    }
}
