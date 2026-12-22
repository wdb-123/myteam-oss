import Foundation

/// A project leaves this computer as one file: its files, the team, the shared memory and every tool's conversations.
/// Also its machines' cards, the studio's pictures and films, and the reports of daily tasks.
/// Accounts and keys are never included. Saved passwords travel sealed and need the recovery code.
public enum Migration {
    public static let fileExtension = "myteampack"

    struct Manifest: Codable {
        struct Project: Codable { let path, folder: String; let conversations: Int }
        /// A folder of daily reports outside every project.
        struct Shelf: Codable { let path, folder: String }
        /// 2: an older version would leave media and reports behind without saying so.
        var format = 1
        let created: Date
        let projects: [Project]
        var shelves: [Shelf]?
    }
    private struct Talk: Codable { let project: String; let turns: [ToolTurn] }

    public struct Summary: Sendable {
        public let projects, files, conversations: Int
        public let notIncluded: [String]
        public var devices = 0, media = 0, reports = 0
        /// Recorded in the studio, but the file is gone.
        public var missingMedia: [String] = []
        /// Cards someone wrote a password into. The package is not encrypted.
        public var exposed: [String] = []
    }

    /// Folders that tools rebuild or download again.
    static let skipped: Set<String> = [".build", "build", "DerivedData", "node_modules", ".venv", "venv", "__pycache__", ".DS_Store"]

    /// `team` is a finished snapshot of the database. Runs away from the main thread.
    public static func pack(team: URL, projects: [String: [ToolTurn]], media: [StudioAsset] = [], library: StudioLibrary = StudioLibrary(), routines: [Routine] = [], to destination: URL) throws -> Summary {
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("myteam-pack-\(UUID().uuidString)")
        let root = stage.appendingPathComponent("Myteam 迁移包")
        try fm.createDirectory(at: root.appendingPathComponent("projects"), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: stage) }
        try fm.copyItem(at: team, to: root.appendingPathComponent("team.sqlite3"))
        var listed: [Manifest.Project] = [], names = Set<String>(), files = 0, left: [String] = [], cards: [DeviceCard] = []
        func unused(_ path: String) -> String {
            let base = URL(fileURLWithPath: path).lastPathComponent
            var name = base, n = 2
            while !names.insert(name.lowercased()).inserted { name = "\(base) \(n)"; n += 1 }
            return name
        }
        for path in projects.keys.sorted() {
            let source = URL(fileURLWithPath: path)
            let name = unused(path)
            let target = root.appendingPathComponent("projects/\(name)")
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            let (items, ignored) = try contents(of: source)
            left += ignored.map { name + "/" + $0 }
            for item in items {
                let to = target.appendingPathComponent(item)
                try fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                try fm.copyItem(at: source.appendingPathComponent(item), to: to)
            }
            files += items.count
            cards += DeviceCard.load(source)
            listed.append(.init(path: path, folder: name, conversations: projects[path]?.count ?? 0))
        }
        let shelf = try pack(routines, outside: projects.keys.map { $0 }, into: root, name: unused)
        let (carried, missing) = try pack(media, from: library, into: root)
        let encoder = JSONEncoder()
        let format = carried == 0 && shelf.list.isEmpty ? 1 : 2
        try encoder.encode(Manifest(format: format, created: Date(), projects: listed, shelves: shelf.list)).write(to: root.appendingPathComponent("manifest.json"))
        try encoder.encode(projects.map { Talk(project: $0.key, turns: $0.value) }).write(to: root.appendingPathComponent("conversations.json"))
        let packed = stage.appendingPathComponent("pack.zip")
        try run("/usr/bin/ditto", ["-c", "-k", "--sequesterRsrc", "--keepParent", root.path, packed.path])
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: packed.path)
        // Confirmed by the save panel when the name was already taken.
        if fm.fileExists(atPath: destination.path) { _ = try fm.replaceItemAt(destination, withItemAt: packed) }
        else { try fm.moveItem(at: packed, to: destination) }
        return Summary(projects: listed.count, files: files, conversations: projects.values.reduce(0) { $0 + $1.count }, notIncluded: left,
                       devices: cards.count, media: carried, reports: shelf.files, missingMedia: missing, exposed: cards.filter(\.exposed).map(\.name))
    }

    private static func regular(_ url: URL) -> Bool { (try? FileManager.default.attributesOfItem(atPath: url.path)[.type] as? FileAttributeType) == .typeRegular }

    /// Reports inside a project already travel with it. From any other folder only what Myteam wrote is taken: it may be the user's Documents.
    private static func pack(_ routines: [Routine], outside projects: [String], into root: URL, name: (String) -> String) throws -> (list: [Manifest.Shelf], files: Int) {
        let fm = FileManager.default
        var list: [Manifest.Shelf] = [], files = 0
        for (path, owners) in Dictionary(grouping: routines.filter { $0.folder.hasPrefix("/") }, by: \.folder).sorted(by: { $0.key < $1.key }) where !projects.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
            let shelf = Manifest.Shelf(path: path, folder: name(path)), target = root.appendingPathComponent("reports/\(shelf.folder)")
            try fm.createDirectory(at: target, withIntermediateDirectories: true)
            for file in (try? fm.contentsOfDirectory(at: URL(fileURLWithPath: path), includingPropertiesForKeys: nil)) ?? [] where regular(file) && owners.contains(where: { $0.wrote(file) }) {
                try fm.copyItem(at: file, to: target.appendingPathComponent(file.lastPathComponent))
                files += 1
            }
            list.append(shelf)
        }
        return (list, files)
    }

    private static func pack(_ media: [StudioAsset], from library: StudioLibrary, into root: URL) throws -> (count: Int, missing: [String]) {
        let fm = FileManager.default, box = StudioLibrary(folder: root.appendingPathComponent("media"))
        var seen = Set<UUID>(), present: [StudioAsset] = [], missing: [String] = [], size: Int64 = 0
        for item in media where seen.insert(item.id).inserted {
            let file = library.url(item)
            guard regular(file) else { missing.append(item.name); continue }
            present.append(item)
            size += (try fm.attributesOfItem(atPath: file.path)[.size] as? Int64) ?? 0
        }
        // Copies cost nothing on this disk; the package itself needs the room.
        if let free = try root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage, free > 0, free < size + 500_000_000 {
            throw ClientError("磁盘空间不够：宣发素材有 \(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))，请先腾出空间。")
        }
        for item in present { try fm.copyItem(at: library.url(item), to: box.prepare(item)) }
        return (present.count, missing)
    }

    /// With Git: its history, plus every file it does not ignore. Without: everything except rebuildable folders.
    /// The machines' cards are kept out of Git on purpose, not out of the move.
    private static func contents(of root: URL) throws -> (items: [String], ignored: [String]) {
        let fm = FileManager.default
        func present(_ item: String) -> Bool { (try? fm.attributesOfItem(atPath: root.appendingPathComponent(item).path)) != nil }
        if present(".git") {
            func list(_ args: [String]) throws -> [String] {
                String(decoding: try run("/usr/bin/git", ["-C", root.path, "ls-files", "-z"] + args), as: UTF8.self).split(separator: "\0").map(String.init)
            }
            let kept = Array(Set(try list(["-c", "-o", "--exclude-standard"]))).map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }.filter(present).sorted()
            let ignored = try list(["-o", "-i", "--exclude-standard", "--directory"]).filter { item in !item.split(separator: "/").contains { skipped.contains(String($0)) } }
            let cards = DeviceCard.folder + "/", place = root.appendingPathComponent(DeviceCard.folder)
            let own = (try? fm.contentsOfDirectory(at: place, includingPropertiesForKeys: nil)) ?? []
            let added = own.filter(regular).map { cards + $0.lastPathComponent }.filter { !kept.contains($0) }
            return ([".git"] + kept + added, ignored.filter { $0 != cards && !added.contains($0) })
        }
        var items: [String] = []
        let walk = fm.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey], options: [.producesRelativePathURLs])
        while let url = walk?.nextObject() as? URL {
            if skipped.contains(url.lastPathComponent) { walk?.skipDescendants(); continue }
            let info = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            if info.isDirectory != true || info.isSymbolicLink == true { items.append(url.relativePath) }
        }
        return (items, [])
    }

    /// Unpacks next to existing files without touching them, and returns a team database ready to be used.
    @MainActor public static func restore(_ package: URL, into folder: URL, database: URL, library: StudioLibrary = StudioLibrary()) async throws -> Summary {
        let fm = FileManager.default
        let stage = fm.temporaryDirectory.appendingPathComponent("myteam-unpack-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: stage) }
        let (manifest, talks, map, files, shelves) = try await Task.detached(priority: .userInitiated) { () throws -> (Manifest, [Talk], [String: String], Int, [String: URL]) in
            let fm = FileManager.default
            try fm.createDirectory(at: stage, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            do { try run("/usr/bin/ditto", ["-x", "-k", package.path, stage.path]) } catch { throw ClientError("这个文件不是完整的 Myteam 迁移包。") }
            let root = stage.appendingPathComponent("Myteam 迁移包")
            let decoder = JSONDecoder()
            guard let data = try? Data(contentsOf: root.appendingPathComponent("manifest.json")), let manifest = try? decoder.decode(Manifest.self, from: data),
                  let text = try? Data(contentsOf: root.appendingPathComponent("conversations.json")), let talks = try? decoder.decode([Talk].self, from: text),
                  fm.fileExists(atPath: root.appendingPathComponent("team.sqlite3").path) else { throw ClientError("这个文件不是完整的 Myteam 迁移包。") }
            guard (1...2).contains(manifest.format) else { throw ClientError("迁移包来自更新的版本，请先更新 Myteam。") }
            guard (manifest.projects.map(\.folder) + (manifest.shelves ?? []).map(\.folder)).allSatisfy({ !$0.isEmpty && !$0.contains("/") && $0 != "." && $0 != ".." }) else { throw ClientError("迁移包内容异常，已停止。") }
            var map: [String: String] = [:], made: [URL] = [], files = 0, shelves: [String: URL] = [:]
            do {
                let base = folder.resolvingSymlinksInPath()
                func place(_ kind: String, _ name: String) throws -> URL {
                    var target = base.appendingPathComponent(name), n = 2
                    while fm.fileExists(atPath: target.path) { target = base.appendingPathComponent("\(name) \(n)"); n += 1 }
                    try fm.moveItem(at: root.appendingPathComponent("\(kind)/\(name)"), to: target)
                    made.append(target)
                    return target
                }
                for project in manifest.projects {
                    let target = try place("projects", project.folder)
                    map[project.path] = target.path
                    files += fm.enumerator(at: target, includingPropertiesForKeys: nil)?.reduce(0) { n, _ in n + 1 } ?? 0
                }
                for shelf in manifest.shelves ?? [] { shelves[shelf.path] = try place("reports", shelf.folder) }
            } catch {
                for url in made { try? fm.removeItem(at: url) }
                throw error
            }
            return (manifest, talks, map, files, shelves)
        }.value
        var media: [URL] = [], reports = 0, devices = 0
        do {
            let source = stage.appendingPathComponent("Myteam 迁移包/team.sqlite3")
            do {
                let team = try TeamDatabase(url: source)
                // Only the reports themselves: their folder may be one that much else is in.
                var moved = map
                for (path, target) in shelves {
                    for name in try fm.contentsOfDirectory(atPath: target.path) { moved[path + "/" + name] = target.path + "/" + name; reports += 1 }
                }
                try team.relocate(moved)
                try team.adopt(talks.flatMap { talk in talk.turns.map { (map[talk.project] ?? talk.project, $0) } })
                var archive = try team.load()
                if var items = archive.business?.resources {
                    for i in items.indices { items[i].project = map[items[i].project] ?? items[i].project }
                    archive.business?.resources = items
                }
                for i in (archive.business?.routines ?? []).indices {
                    if let target = archive.business?.routines?[i].folder, let place = shelves[target] { archive.business?.routines?[i].folder = place.path }
                }
                let box = StudioLibrary(folder: stage.appendingPathComponent("Myteam 迁移包/media"))
                for item in (archive.business?.campaigns ?? []).flatMap({ $0.assets ?? [] }) where regular(box.url(item)) {
                    // The same item is already here when a team returns to its old computer.
                    guard !fm.fileExists(atPath: library.url(item).path) else { continue }
                    let target = try library.prepare(item)
                    try fm.moveItem(at: box.url(item), to: target)
                    media.append(target)
                    try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
                }
                devices = map.values.reduce(0) { $0 + DeviceCard.load(URL(fileURLWithPath: $1)).count }
                archive.projects.reconnect(dropOrigins: true)
                try team.save(archive)
                try team.backup(to: database)
            }
        } catch {
            for url in map.values.map({ URL(fileURLWithPath: $0) }) + Array(shelves.values) + media { try? fm.removeItem(at: url) }
            throw error
        }
        return Summary(projects: manifest.projects.count, files: files, conversations: talks.reduce(0) { $0 + $1.turns.count }, notIncluded: [],
                       devices: devices, media: media.count, reports: reports)
    }

    /// Where a restored team waits until the next launch, when nothing has the old one open.
    public static func pending(for database: URL) -> URL { database.deletingLastPathComponent().appendingPathComponent("team-restored.sqlite3") }

    /// Called before the database is opened. The previous team is kept beside it.
    public static func adoptPending(for database: URL) throws {
        let fm = FileManager.default, waiting = pending(for: database)
        guard fm.fileExists(atPath: waiting.path) else { return }
        let stamp = DateFormatter()
        stamp.locale = Locale(identifier: "en_US_POSIX")
        stamp.dateFormat = "yyyyMMdd-HHmmss"
        let old = database.deletingLastPathComponent().appendingPathComponent("team-before-restore-\(stamp.string(from: Date())).sqlite3")
        // The side files belong to the old database and must move with it.
        for suffix in ["-wal", "-shm", ""] where fm.fileExists(atPath: database.path + suffix) {
            try fm.moveItem(atPath: database.path + suffix, toPath: old.path + suffix)
        }
        try fm.moveItem(at: waiting, to: database)
    }

    @discardableResult private static func run(_ tool: String, _ args: [String]) throws -> Data {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let data = output.fileHandleForReading.readDataToEndOfFile()
        // waitUntilExit can hang when several programs end at once.
        while process.isRunning { usleep(5_000) }
        guard process.terminationStatus == 0 else { throw ClientError("\(URL(fileURLWithPath: tool).lastPathComponent) 没有完成（\(process.terminationStatus)）。") }
        return data
    }
}
