import Foundation
import SQLite3

/// One conversation the user had in Codex, Cursor or Claude Code. Only a short description; the text stays with the tool.
public struct ToolSession: Identifiable, Codable, Equatable, Sendable {
    public let engine: Engine
    public let session: String
    public var title: String
    /// A folder on this Mac, or the folder on the server the user was connected to.
    public let folder: String
    public let remote: Bool
    /// When something last happened in it.
    public var changed: Date
    public let exchanges: Int
    /// Most talked about first.
    public let topics: [TeamResource.Topic]
    /// Something in it looks like a password or key.
    public var secret: Bool
    /// What the user said at the start, in the middle and at the end.
    public let glimpse: [String]
    /// Unchanged conversations are not read again.
    let stamp: String
    /// A changed conversation is read from here on.
    var mark: ReadMark?
    /// Pointer only. Show an excerpt from the redacted answer, never from a
    /// Codex progress message, even if a later exchange is still in flight.
    var latestAnswerKey: String?
    /// Raise the number when more kinds of passwords are recognised: everything is then read and cleaned again.
    static let rules = "r5 "
    public var upToDate: Bool { stamp.hasPrefix(Self.rules) }

    public var id: String { engine.rawValue + ":" + session }
    public var fields: [TeamResource.Field] {
        var result: [TeamResource.Field] = []
        for topic in topics where !result.contains(topic.field) { result.append(topic.field) }
        return result.isEmpty ? [.code] : result
    }
    public var place: String {
        let parts = folder.split(separator: "/").map(String.init)
        return parts.isEmpty ? "未知文件夹" : parts.suffix(remote ? 2 : 1).joined(separator: "/")
    }
}

/// One question and everything that was answered, as kept by Myteam.
public struct SavedTurn: Equatable, Sendable {
    /// Finds the same exchange again when the conversation is read later.
    public let key: String
    var branchStart = false
    // Import-only evidence. Only a confirmed final can supersede a longer Codex answer.
    var finalAnswer = false
    var interimOnly = false
    public let user, reply: String
    public let date: Date?
    public init(key: String, user: String, reply: String, date: Date?) { (self.key, self.user, self.reply, self.date) = (key, user, reply, date) }
}

public struct CatalogEntry: Identifiable, Equatable, Sendable {
    public let session: ToolSession
    public var chosen: Bool
    /// The member picked by the user. Nil follows the suggestion.
    public var owner: String?
    /// The project picked by the user, or else the one the folder and the text point to.
    public var project: String?
    public let guess: String?
    /// Exchanges kept by Myteam. Can exceed what the tool still has.
    public let kept: Int
    public var id: String { session.id }
    public var filed: String? { project ?? guess }
}

/// Finds the user's own conversations in all three tools. Reads only, stays on this Mac and asks no AI.
public struct SessionCatalog: Sendable {
    private let home: URL
    public init(home: URL = FileManager.default.homeDirectoryForCurrentUser) { self.home = home }

    /// Slow: call it away from the main thread. `keep` receives the full text of every new or changed conversation.
    /// With `saved`, what Myteam keeps of a conversation, only what came after it is read; `keep` then receives no more than that.
    /// `progress`: how many of the conversations that have to be read are done.
    /// `unread` names tools whose store exists but could not be read.
    /// `missing` counts the user's conversations on Codex's own list that were neither read now nor known before.
    /// `parts` leads from the later files of a conversation to the conversation.
    public func scan(known: [ToolSession] = [], keep: (ToolSession, [SavedTurn]) -> Void = { _, _ in }, raw: ((ToolSession, [SavedTurn]) -> Void)? = nil,
                     saved: (String) -> [SavedTurn] = { _ in [] }, progress: (Int, Int) -> Void = { _, _ in }) -> (sessions: [ToolSession], unread: Set<Engine>, missing: Int, parts: [String: String]) {
        let before = Dictionary(known.map { ($0.id, $0) }, uniquingKeysWith: { $1 })
        var found: [String: ToolSession] = [:]
        var unread: Set<Engine> = [], hidden = Set<String>()
        let store = home.appendingPathComponent("Library/Application Support/Cursor/User/globalStorage/state.vscdb")
        if FileManager.default.fileExists(atPath: store.path) {
            // Cursor's own store also holds conversations on servers, which never become files here.
            if let result = cursor(store, before, keep, raw) {
                for item in result.items { found[item.id] = item }
                hidden = result.hidden
            } else { unread.insert(.cursor) }
        }
        // Not the shared reader: it would keep the text of every conversation in memory.
        let list = codexList()
        var seen = Set<String>(), parts: [String: String] = [:]
        var waiting: [ToolHistory.Kept] = []
        ToolHistory(home: home).everywhere { item in
            let id = item.engine.rawValue + ":" + item.id
            guard item.engine != .codex || list[item.id]?.archived != true else { return }
            for part in item.parts { parts[item.engine.rawValue + ":" + part] = id }
            guard Self.own(item.folder), found[id] == nil, item.engine != .cursor || !hidden.contains(item.id) else { return }
            if let old = before[id], old.stamp == stamp(item) {
                let now = listed(old, list[old.session])
                found[id] = now
                if now != old { keep(now, []) }
            } else { waiting.append(item) }
        }
        let cursorFolders = waiting.contains { $0.engine == .cursor } ? Self.cursorFolders(in: home) : [:]
        // On the first scan after an upgrade, make current work available first.
        waiting.sort { $0.changed > $1.changed }
        for (done, item) in waiting.enumerated() {
            if Task.isCancelled { break }
            progress(done, waiting.count)
            autoreleasepool { take(item) }
        }
        func stamp(_ item: ToolHistory.Kept) -> String { "\(ToolSession.rules)\(item.size)-\(item.changed.timeIntervalSince1970)" }
        /// Named and ordered as in Codex itself.
        func listed(_ session: ToolSession, _ entry: Listed?) -> ToolSession {
            var session = session
            guard session.engine == .codex, let entry else { return session }
            if let name = entry.name { session.title = Self.line(name, 48) }
            if let active = entry.active { session.changed = active }
            return session
        }
        func take(_ item: ToolHistory.Kept) {
            let id = item.engine.rawValue + ":" + item.id, old = before[id].flatMap { $0.upToDate ? $0 : nil }
            // Conversations only grow, so what is kept and what came after it make the whole.
            var earlier = raw == nil && old?.mark != nil ? saved(id) : []
            guard let reading = item.read(earlier.contains { $0.key == old?.mark?.key } ? old?.mark : nil) else { unread.insert(item.engine); found[id] = before[id]; return }
            seen.insert(item.id)
            let fresh = Set(reading.turns.map(\.key))
            if reading.resumed { earlier.removeAll { fresh.contains($0.key) } } else { earlier = [] }
            let turns = earlier + reading.turns
            // Cursor does not say who started a conversation. One question outside its own window came from a program.
            guard turns.first?.user.hasPrefix("你是 Myteam 的 ") != true, item.engine != .cursor || turns.count > 1 else { return }
            let folder: String
            if item.engine == .cursor {
                // A transcript slug is lossy. Never infer access from a fabricated absolute path.
                if let prior = before[id], !prior.remote, Self.cursorSlug(prior.folder) == item.folder {
                    folder = prior.folder
                } else {
                    folder = cursorFolders[item.folder] ?? ""
                }
            } else { folder = item.folder }
            guard var session = Self.describe(item.engine, item.id, folder: folder, remote: false, changed: turns.last?.date ?? item.changed, turns, stamp: stamp(item)) else { return }
            session = listed(session, list[item.id])
            session.mark = reading.mark
            session.latestAnswerKey = reading.turns.last { !$0.interimOnly && !$0.reply.isEmpty }?.key
                ?? (reading.resumed ? old?.latestAnswerKey : nil)
            if before[id]?.secret == true { session.secret = true }
            found[id] = session
            raw?(session, reading.turns)
            keep(session, reading.turns.map(Self.redacted))
        }
        let missing = list.count { id, entry in !entry.archived && Self.own(entry.folder) && !seen.contains(id) && found["Codex:" + id] == nil && before["Codex:" + id] == nil }
        return (found.values.sorted { $0.changed > $1.changed }, unread, missing, parts)
    }

    private struct Listed { let name: String?, folder: String, archived: Bool, active: Date? }

    /// Codex's own list of the conversations the user started. Empty when there is none or its layout has changed; the files are then all there is.
    private func codexList() -> [String: Listed] {
        let folder = home.appendingPathComponent(".codex")
        func number(_ name: String) -> Int { Int(name.dropFirst(6).dropLast(7)) ?? -1 }
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasPrefix("state_") && $0.hasSuffix(".sqlite") }
        guard let name = names.max(by: { number($0) < number($1) }) else { return [:] }
        var pointer: OpaquePointer?, stmt: OpaquePointer?, result: [String: Listed] = [:]
        defer { sqlite3_finalize(stmt); sqlite3_close(pointer) }
        pointer = Self.open(folder.appendingPathComponent(name))
        guard pointer != nil else { return [:] }
        guard sqlite3_prepare_v2(pointer, "SELECT id,name,cwd,archived,recency_at FROM threads WHERE source IN ('vscode','cli') AND first_user_message NOT LIKE '你是 Myteam 的 %'", -1, &stmt, nil) == SQLITE_OK else { return [:] }
        func text(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
        while sqlite3_step(stmt) == SQLITE_ROW {
            let active = sqlite3_column_double(stmt, 4), name = text(1).trimmingCharacters(in: .whitespacesAndNewlines)
            result[text(0)] = Listed(name: name.isEmpty ? nil : name, folder: text(2), archived: sqlite3_column_int(stmt, 3) != 0, active: active > 0 ? Date(timeIntervalSince1970: active) : nil)
        }
        return result
    }

    /// Logins from all conversations and from this Mac's own connection settings. The text leaves this function only as findings.
    public func credentials() -> (findings: [Finding], hosts: [KnownHost]) {
        var findings: [Finding] = []
        _ = scan(raw: { session, turns in
            for turn in turns {
                let source = Credential.Source(talk: session.id, title: session.title, date: turn.date ?? session.changed)
                findings += CredentialFinder.find(turn.user, source: source)
                findings += CredentialFinder.find(turn.reply, source: source, typed: false)
            }
        })
        let folder = home.appendingPathComponent(".ssh")
        let hosts = KnownHost.read((try? String(contentsOf: folder.appendingPathComponent("config"), encoding: .utf8)) ?? "")
        var files = Set(hosts.flatMap(\.keys))
        for file in (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [] where file.hasPrefix("id_") && !file.hasSuffix(".pub") { files.insert("~/.ssh/" + file) }
        for file in files.sorted() {
            let path = file.hasPrefix("~/") ? home.path + file.dropFirst(1) : file
            guard let size = try? FileManager.default.attributesOfItem(atPath: path)[.size] as? Int, size < 50_000,
                  let text = try? String(contentsOfFile: path, encoding: .utf8), text.contains("PRIVATE KEY") else { continue }
            let changed = try? FileManager.default.attributesOfItem(atPath: path)[.modificationDate] as? Date
            // A key is found again by its file.
            findings.append(Finding(.key, text, host: file, source: .init(talk: nil, title: file, date: changed)))
        }
        // "root@gpu1" means the machine this Mac knows by that name.
        let names = Dictionary(hosts.flatMap { host in host.names.map { ($0.lowercased(), host) } }, uniquingKeysWith: { a, _ in a })
        for i in findings.indices where findings[i].kind != .key {
            guard let host = names[findings[i].host] else { continue }
            findings[i].host = host.address
            if findings[i].port.isEmpty { findings[i].port = host.port }
            if findings[i].user.isEmpty { findings[i].user = host.user }
        }
        return (findings, hosts)
    }

    /// Tests, builds and throw-away folders are not the user's work.
    static func own(_ folder: String) -> Bool {
        let path = folder.hasPrefix("/private/") ? String(folder.dropFirst(8)) : folder
        if ["/tmp/", "/var/folders/"].contains(where: path.hasPrefix) || path == "/tmp" { return false }
        // Cursor's names have every separator replaced.
        if ["private-tmp-", "tmp-", "private-var-folders-", "var-folders-"].contains(where: path.hasPrefix) || path.contains("-build-memory-check") { return false }
        return !path.split(separator: "/").contains { $0.hasPrefix(".") }
    }

    private static func cursorSlug(_ path: String) -> String {
        String(ToolHistory.slug(path).drop { $0 == "-" })
    }

    /// Cursor only records a flattened path in the transcript name. Read its
    /// workspace metadata without traversing user folders or waking network mounts.
    package static func cursorFolders(in home: URL) -> [String: String] {
        let root = home.appendingPathComponent("Library/Application Support/Cursor/User/workspaceStorage")
        let entries = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var paths: [String: Set<String>] = [:]
        for entry in entries {
            guard let data = try? Data(contentsOf: entry.appendingPathComponent("workspace.json")),
                  let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let uri = object["folder"] as? String, let url = URL(string: uri),
                  url.isFileURL, (url.host ?? "").isEmpty, url.path.hasPrefix("/"), own(url.path),
                  !SecretarySession.isPrivate(url.path) else { continue }
            paths[cursorSlug(url.path), default: []].insert(url.path)
        }
        return paths.compactMapValues { $0.count == 1 ? $0.first : nil }
    }

    static func describe(_ engine: Engine, _ session: String, folder: String, remote: Bool, changed: Date, _ turns: [SavedTurn], stamp: String) -> ToolSession? {
        // Remove a shared login line before generating any summary. Other sensitive
        // content marks the redacted transcript for technical access only.
        let replies = turns.map { maskSharedPassword($0.reply) }
        let said = turns.map { maskSharedPassword($0.user).trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !said.isEmpty else { return nil }
        // What the user asks about counts. The answers only matter when the questions say nothing.
        var counts: [TeamResource.Topic: Int] = [:]
        for text in said { for topic in TeamResource.Topic.matches(String(text.prefix(2_000))) { counts[topic, default: 0] += 1 } }
        if counts.isEmpty { for text in replies { for topic in TeamResource.Topic.matches(String(text.prefix(2_000))) { counts[topic, default: 0] += 1 } } }
        let enough = max(1, said.count / 12)
        let order = TeamResource.Topic.allCases
        let topics = counts.filter { $0.value >= enough }.sorted { ($1.value, order.firstIndex(of: $0.key)!) < ($0.value, order.firstIndex(of: $1.key)!) }.map(\.key)
        let telling = said.first { $0.count >= 6 } ?? said[0]
        var picks: [Int] = []
        for i in [0, said.count / 2, said.count - 1] where !picks.contains(i) { picks.append(i) }
        return ToolSession(engine: engine, session: session, title: line(telling, 48), folder: folder, remote: remote, changed: changed,
                           exchanges: said.count, topics: Array(topics.prefix(3)), secret: (said + replies).contains(where: holdsSecret),
                           glimpse: picks.map { line(said[$0], 90) }, stamp: stamp)
    }

    /// Wider than for notes: people paste a login as "密码 abc123", a whole key file or a proxy link.
    private static let secret = MemoryNotes.secret
        + #"|(?i:sshpass\s+-p\s*\S+|(密码|口令)(是|为)\s*\S{4,})"#
        + #"|(?i:(密码|口令|passw(or)?d|passphrase|\bpwd)["'`*]*\s*(是|为|is)?[\s:=：,，"'`*]*(?=[!-~]*[0-9!@#$%^&*])[!-~]{5,})"#
        // Simple ones too: "密码1", but not "密码12位".
        + #"|(密码|口令)\s*[0-9]+(?![0-9]*\s*[位次个种条天年月.、)）])"#
        + #"|(?i:\b(ssr?|vmess|vless|trojan|hysteria2?|tuic)://\S+|(PrivateKey|PresharedKey)\s*=\s*\S+|://[^/\s:@]+:[^/\s@]+@|\bbearer\s+[a-z0-9._-]{16,})"#
    static func holdsSecret(_ text: String) -> Bool { text.range(of: secret, options: .regularExpression) != nil }

    // A plural Chinese login declaration can contain several credentials and
    // punctuation. Keep none of that line, even in the title or question sample.
    static func maskSharedPassword(_ text: String) -> String {
        guard text.contains("密码") || text.contains("口令") else { return text }
        return text.replacingOccurrences(of: #"(?:密码|口令)[ \t]*(?:都|均|全都|全部|统一)[ \t]*(?:是|为|[=:：])[^\r\n]*"#,
                                         with: "〔登录信息已隐去〕", options: .regularExpression)
    }

    /// Passwords and keys do not belong in an archive that members may draw on later.
    static func clean(_ text: String) -> String {
        var text = maskSharedPassword(text)
        if text.contains("ssh "), text.contains("@"), text.contains("\n") {
            text = CredentialFinder.maskLoginLines(text)
        }
        guard holdsSecret(text) else { return text }
        // The whole block, not only its first line.
        return text.replacingOccurrences(of: #"(?s)-----BEGIN.*?(-----END[^\n]*|\z)"#, with: "〔密钥已隐去〕", options: .regularExpression)
            .replacingOccurrences(of: secret, with: "〔密码已隐去〕", options: .regularExpression)
    }

    static func redacted(_ turn: SavedTurn) -> SavedTurn {
        var cleanTurn = SavedTurn(key: turn.key, user: clean(turn.user), reply: clean(turn.reply), date: turn.date)
        cleanTurn.finalAnswer = turn.finalAnswer
        cleanTurn.interimOnly = turn.interimOnly
        return cleanTurn
    }

    private static func line(_ text: String, _ length: Int) -> String {
        // Hidden before shortening, so that a cut cannot leave half a key behind.
        let flat = clean(text).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return flat.count > length ? flat.prefix(length) + "…" : flat
    }

    /// A tool's database, never written to. One in write-ahead mode cannot be opened this way while its tool is closed, but then nobody changes it either.
    private static func open(_ file: URL) -> OpaquePointer? {
        func attempt(_ name: String, _ flags: Int32) -> OpaquePointer? {
            var pointer: OpaquePointer?
            if sqlite3_open_v2(name, &pointer, SQLITE_OPEN_READONLY | flags, nil) == SQLITE_OK {
                sqlite3_busy_timeout(pointer, 2000)
                if sqlite3_exec(pointer, "SELECT count(*) FROM sqlite_master", nil, nil, nil) == SQLITE_OK { return pointer }
            }
            sqlite3_close(pointer)
            return nil
        }
        if let pointer = attempt(file.path, 0) { return pointer }
        guard !FileManager.default.fileExists(atPath: file.path + "-wal"), let path = file.path.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) else { return nil }
        return attempt("file:\(path)?immutable=1", SQLITE_OPEN_URI)
    }

    // MARK: Cursor

    private func cursor(_ store: URL, _ before: [String: ToolSession], _ keep: (ToolSession, [SavedTurn]) -> Void, _ raw: ((ToolSession, [SavedTurn]) -> Void)?) -> (items: [ToolSession], hidden: Set<String>)? {
        var pointer: OpaquePointer?
        defer { sqlite3_close(pointer) }
        pointer = Self.open(store)
        guard let pointer else { return nil }
        func rows(_ query: String, _ args: [String], _ body: ([String?]) -> Void) -> Bool {
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(pointer, query, -1, &stmt, nil) == SQLITE_OK else { return false }
            defer { sqlite3_finalize(stmt) }
            for (i, arg) in args.enumerated() { sqlite3_bind_text(stmt, Int32(i + 1), arg, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
            while true {
                let step = sqlite3_step(stmt)
                if step == SQLITE_DONE { return true }
                guard step == SQLITE_ROW else { return false }
                autoreleasepool { body((0..<sqlite3_column_count(stmt)).map { sqlite3_column_text(stmt, $0).map { String(cString: $0) } }) }
            }
        }
        struct Head { let id: String, created: Double, changed: Double, count: Int, place: String? }
        var heads: [Head] = []
        guard rows("""
            SELECT substr(key,14), json_extract(value,'$.createdAt'), json_extract(value,'$.lastUpdatedAt'),
              json_array_length(value,'$.fullConversationHeadersOnly'), json_extract(value,'$.workspaceIdentifier')
            FROM cursorDiskKV WHERE key>='composerData:' AND key<'composerData;' AND json_valid(value)
              AND json_array_length(value,'$.fullConversationHeadersOnly')>0 AND json_extract(value,'$.subagentInfo') IS NULL
            """, [], { r in
                heads.append(Head(id: r[0] ?? "", created: Double(r[1] ?? "") ?? 0, changed: Double(r[2] ?? "") ?? 0, count: Int(r[3] ?? "") ?? 0, place: r[4]))
            }) else { return nil }
        // Newer versions keep the folder and the marks for helpers and archived conversations in a table of their own.
        var places: [String: String] = [:], hidden = Set<String>()
        _ = rows("SELECT composerId, isSubagent OR isArchived, json_extract(value,'$.workspaceIdentifier') FROM composerHeaders WHERE json_valid(value)", []) { r in
            guard let id = r[0] else { return }
            if r[1] == "1" { hidden.insert(id) }
            places[id] = r[2]
        }
        var result: [ToolSession] = []
        for head in heads where !hidden.contains(head.id) {
            if Task.isCancelled { break }
            let (folder, remote) = Self.place(head.place ?? places[head.id])
            if SecretarySession.isPrivate(folder) { hidden.insert(head.id); continue }
            let stamp = "\(ToolSession.rules)\(head.count)-\(head.changed)"
            if let old = before[Engine.cursor.rawValue + ":" + head.id], old.stamp == stamp { result.append(old); continue }
            guard folder.isEmpty || remote || Self.own(folder) else { continue }
            var texts: [String: (user: Bool, text: String)] = [:], order: [String] = []
            guard rows("SELECT substr(key,?), json_extract(value,'$.type'), json_extract(value,'$.text') FROM cursorDiskKV WHERE key>=? AND key<? AND json_valid(value) AND json_extract(value,'$.text')<>''",
                       [String(("bubbleId:" + head.id + ":").count + 1), "bubbleId:\(head.id):", "bubbleId:\(head.id);"], { r in
                           if let id = r[0], let text = r[2] { texts[id] = (r[1] == "1", text) }
                       }),
                  rows("SELECT json_extract(h.value,'$.bubbleId') FROM cursorDiskKV c, json_each(c.value,'$.fullConversationHeadersOnly') h WHERE c.key=?",
                       ["composerData:" + head.id], { r in if let id = r[0] { order.append(id) } }) else { return nil }
            var turns: [SavedTurn] = [], open: (key: String, user: String, reply: [String])?
            func close() { if let item = open { turns.append(SavedTurn(key: item.key, user: item.user, reply: item.reply.joined(separator: "\n\n"), date: nil)) } }
            for id in order {
                guard let item = texts[id] else { continue }
                if item.user { close(); open = (id, item.text, []) } else { open?.reply.append(item.text) }
            }
            close()
            guard turns.first?.user.hasPrefix("你是 Myteam 的 ") != true,
                  var item = Self.describe(.cursor, head.id, folder: folder, remote: remote, changed: Date(timeIntervalSince1970: max(head.changed, head.created) / 1000), turns, stamp: stamp) else { continue }
            item.latestAnswerKey = turns.last { !$0.reply.isEmpty }?.key
            if before[item.id]?.secret == true { item.secret = true }
            result.append(item)
            raw?(item, turns)
            keep(item, turns.map(Self.redacted))
        }
        return (result, hidden)
    }

    static func place(_ identifier: String?) -> (folder: String, remote: Bool) {
        guard let data = identifier?.data(using: .utf8), let item = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return ("", false) }
        let uri = item["uri"] as? [String: Any] ?? item["configPath"] as? [String: Any] ?? [:]
        let path = uri["path"] as? String ?? uri["fsPath"] as? String ?? ""
        return (path, uri["scheme"] as? String == "vscode-remote")
    }
}

/// Which project a conversation belongs to, told from where it took place and what was talked about.
public enum ProjectGuess {
    /// "x-dec-v1.1.7" and "X-Dec" are the same project.
    static func name(_ folder: String) -> String? {
        let parts = folder.split(separator: "/").map(String.init)
        guard let last = parts.last else { return nil }
        // A home folder or the top of a disk holds everything.
        if parts.count <= 2 || parts.count == 3 && parts[0] == "Users" && ["Desktop", "Documents", "Downloads"].contains(last) { return nil }
        // Codex makes a dated folder for every conversation without a project.
        if last.hasPrefix(".") || folder.contains(/\/Codex\/\d{4}-\d\d-\d\d\/[^\/]+$/) { return nil }
        return last.replacingOccurrences(of: #"[-_ ]v?\d+(\.\d+)+$"#, with: "", options: .regularExpression)
    }

    /// `said` returns how many of a conversation's questions mention a word.
    public static func all(_ sessions: [ToolSession], mentions: (String, String) -> Int) -> [String: String] {
        // A folder that contains another conversation's folder is a place to keep projects, not a project.
        // The same holds for the same name on another computer.
        let containers = Set(sessions.flatMap { $0.folder.lowercased().split(separator: "/").dropLast().map(String.init) })
        var shown: [String: String] = [:], result: [String: String] = [:], open: [ToolSession] = []
        for item in sessions.sorted(by: { $0.exchanges > $1.exchanges }) {
            guard let found = name(item.folder), !containers.contains(found.lowercased()) else { open.append(item); continue }
            if shown[found.lowercased()] == nil { shown[found.lowercased()] = found }
            result[item.id] = shown[found.lowercased()]
        }
        for item in open {
            let counts = shown.filter { $0.key.count >= 4 }.map { ($0.value, mentions(item.id, $0.key)) }.filter { $0.1 >= max(2, item.exchanges / 20) }
            if let best = counts.max(by: { ($0.1, $1.0) < ($1.1, $0.0) }) { result[item.id] = best.0 }
        }
        return result
    }
}

public extension Workspace {
    /// The member whose job is closest to what the conversation is about, special fields before their lead.
    func suggestedOwner(for session: ToolSession) -> Role? {
        let staff = active
        func subjects(_ role: Role, _ job: Bool) -> [TeamResource.Topic] {
            TeamResource.Topic.matches(([role.title] + (job ? [role.responsibility] : []) + role.keywords).joined(separator: " "))
        }
        for topic in session.topics {
            // Networks and machines are looked after by whoever runs the servers.
            for wanted in [topic] + (topic == .network || topic == .device ? [.compute] : []) {
                let fitting = staff.filter { subjects($0, true).contains(wanted) }
                func rank(_ role: Role) -> (Int, Int, Int) { (lead(of: role) == nil ? 1 : 0, subjects(role, false).contains(wanted) ? 0 : 1, subjects(role, true).count) }
                if let best = fitting.min(by: { rank($0) < rank($1) }) { return best }
            }
        }
        // Plain software work belongs to whoever leads the developers.
        return staff.first { $0.department == .engineering && lead(of: $0) == nil }
    }
}

/// Looks through the kept text on a connection of its own, so that the window never waits for it.
public struct SavedTalks: Sendable {
    private let file: URL
    public init(_ database: URL) { file = database }

    /// Conversation and number of exchanges that contain the words, all of them.
    public func search(_ query: String) -> [String: Int] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init).prefix(6)
        guard !words.isEmpty else { return [:] }
        var found: [String: Int] = [:]
        let test = words.map { _ in "(instr(lower(user),?)>0 OR instr(lower(reply),?)>0)" }.joined(separator: " AND ")
        read("SELECT session,count(*) FROM tool_turns WHERE \(test) GROUP BY session", words.flatMap { [$0.lowercased(), $0.lowercased()] }) { found[$0] = $1 }
        return found
    }

    /// One conversation as it was kept. Empty when there is none.
    public func turns(of session: String) -> [SavedTurn] {
        var pointer: OpaquePointer?, stmt: OpaquePointer?, turns: [SavedTurn] = []
        defer { sqlite3_finalize(stmt); sqlite3_close(pointer) }
        guard sqlite3_open_v2(file.path, &pointer, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else { return [] }
        sqlite3_busy_timeout(pointer, 2000)
        guard sqlite3_prepare_v2(pointer, "SELECT key,user,reply,date FROM tool_turns WHERE session=? ORDER BY date IS NULL,date,seq", -1, &stmt, nil) == SQLITE_OK else { return [] }
        sqlite3_bind_text(stmt, 1, session, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        func text(_ i: Int32) -> String { sqlite3_column_text(stmt, i).map { String(cString: $0) } ?? "" }
        while sqlite3_step(stmt) == SQLITE_ROW {
            turns.append(SavedTurn(key: text(0), user: text(1), reply: text(2), date: sqlite3_column_type(stmt, 3) == SQLITE_NULL ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, 3))))
        }
        return turns
    }

    public func projects(_ sessions: [ToolSession]) -> [String: String] {
        var known: [String: [String: Int]] = [:]
        return ProjectGuess.all(sessions) { session, word in
            if known[word] == nil {
                var counts: [String: Int] = [:]
                read("SELECT session,count(*) FROM tool_turns WHERE instr(lower(user),?)>0 GROUP BY session", [word]) { counts[$0] = $1 }
                known[word] = counts
            }
            return known[word]?[session] ?? 0
        }
    }

    private func read(_ query: String, _ args: [String], _ row: (String, Int) -> Void) {
        var pointer: OpaquePointer?, stmt: OpaquePointer?
        defer { sqlite3_finalize(stmt); sqlite3_close(pointer) }
        guard sqlite3_open_v2(file.path, &pointer, SQLITE_OPEN_READONLY, nil) == SQLITE_OK,
              sqlite3_prepare_v2(pointer, query, -1, &stmt, nil) == SQLITE_OK else { return }
        sqlite3_busy_timeout(pointer, 2000)
        for (i, arg) in args.enumerated() { sqlite3_bind_text(stmt, Int32(i + 1), arg, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        while sqlite3_step(stmt) == SQLITE_ROW { row(String(cString: sqlite3_column_text(stmt, 0)), Int(sqlite3_column_int(stmt, 1))) }
    }
}
