import Foundation

/// One machine, kept as a readable file in the project. Members may edit it like any other file, so it never holds a password.
public struct DeviceCard: Identifiable, Equatable, Sendable {
    public static let folder = "设备运维"
    public let file: URL
    public let text: String
    public var id: String { file.lastPathComponent }

    public init(file: URL, text: String) { (self.file, self.text) = (file, text) }

    public var name: String {
        text.split(whereSeparator: \.isNewline).first { $0.hasPrefix("# ") }.map { $0.dropFirst(2).trimmingCharacters(in: .whitespaces) } ?? file.deletingPathExtension().lastPathComponent
    }
    /// Every "- 名称：内容" line above the first section.
    public var fields: [(name: String, value: String)] {
        head.compactMap { line in
            guard line.hasPrefix("- "), let cut = line.firstIndex(where: { $0 == "：" || $0 == ":" }) else { return nil }
            return (line[line.index(line.startIndex, offsetBy: 2)..<cut].trimmingCharacters(in: .whitespaces), line[line.index(after: cut)...].trimmingCharacters(in: .whitespaces))
        }
    }
    private var head: [String] { text.components(separatedBy: "\n").prefix { !$0.hasPrefix("## ") } }
    public var notes: String { text.components(separatedBy: "\n").drop { !$0.hasPrefix("## ") }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) }
    public subscript(_ name: String) -> String { fields.first { $0.name == name }?.value ?? "" }
    private func list(_ name: String) -> [String] { self[name].split { "、,，".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    /// "10.0.0.2:2222", without a port when it is the usual one.
    public var places: [String] { list("地址").map { ($0.hasSuffix(":22") ? String($0.dropLast(3)) : $0).lowercased() } }
    public var keys: [String] { list("钥匙") }
    public var names: [String] { list("连接名").map { $0.lowercased() } }
    /// Someone wrote a password into the file.
    public var exposed: Bool { SessionCatalog.holdsSecret(text) }

    /// With one line changed or added. Everything else stays as it was written.
    public func setting(_ name: String, _ value: String) -> String {
        var lines = text.components(separatedBy: "\n")
        let clean = value.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        let end = head.count
        if let i = lines[..<end].firstIndex(where: { $0.hasPrefix("- \(name)：") || $0.hasPrefix("- \(name):") }) { lines[i] = "- \(name)：\(clean)" }
        else if !clean.isEmpty { lines.insert("- \(name)：\(clean)", at: (lines[..<end].lastIndex { $0.hasPrefix("- ") } ?? 0) + 1) }
        return lines.joined(separator: "\n")
    }

    public static func load(_ project: URL) -> [DeviceCard] {
        let files = (try? FileManager.default.contentsOfDirectory(at: project.appendingPathComponent(folder), includingPropertiesForKeys: [.fileSizeKey], options: .skipsHiddenFiles)) ?? []
        return files.filter { $0.pathExtension == "md" && $0.lastPathComponent != "说明.md" && ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) < 200_000 }
            .compactMap { file in (try? String(contentsOf: file, encoding: .utf8)).map { DeviceCard(file: file, text: $0) } }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The machine a password belongs to. Several machines can share an address behind different ports.
    public static func matches(_ item: Credential, in cards: [DeviceCard]) -> [DeviceCard] {
        if item.kind == .key { return cards.filter { $0.keys.contains(item.host) } }
        guard !item.host.isEmpty else { return [] }
        let host = item.host.lowercased()
        let named = cards.filter { $0.names.contains(host) }
        if !named.isEmpty { return named }
        let same = cards.filter { $0.places.contains { $0 == host || $0.hasPrefix(host + ":") } }
        let exact = same.filter { $0.places.contains(item.place.lowercased()) }
        return same.count > 1 && !item.port.isEmpty ? exact : same
    }

    /// Adds a card for every machine that has none. Existing files are never touched. Returns how many are new.
    @discardableResult public static func create(in project: URL, hosts: [KnownHost], items: [Credential]) throws -> Int {
        let fm = FileManager.default, root = project.appendingPathComponent(folder)
        struct Draft { var names: [String], place: String, users: [String], keys: [String] }
        var drafts: [Draft] = []
        for host in hosts {
            let place = host.address + (host.port == "22" ? "" : ":" + host.port)
            if let i = drafts.firstIndex(where: { $0.place == place }) {
                drafts[i].names += host.names
                if !host.user.isEmpty, !drafts[i].users.contains(host.user) { drafts[i].users.append(host.user) }
                drafts[i].keys += host.keys.filter { !drafts[i].keys.contains($0) }
            } else { drafts.append(Draft(names: host.names, place: place, users: host.user.isEmpty ? [] : [host.user], keys: host.keys)) }
        }
        // Machines that were only ever talked about. Accounts on websites are not machines.
        let aliases = Set(drafts.flatMap { $0.names.map { $0.lowercased() } })
        for item in items where item.kind == .password && item.state != .ignored && item.host.wholeMatch(of: /(\d{1,3}\.){3}\d{1,3}/) != nil && !aliases.contains(item.host) {
            if let i = drafts.firstIndex(where: { $0.place == item.place || item.port.isEmpty && $0.place.hasPrefix(item.host + ":") }) {
                if !item.user.isEmpty, !drafts[i].users.contains(item.user) { drafts[i].users.append(item.user) }
            } else { drafts.append(Draft(names: [], place: item.place, users: item.user.isEmpty ? [] : [item.user], keys: [])) }
        }
        let known = Set(load(project).flatMap(\.places))
        let missing = drafts.filter { !known.contains($0.place) }
        guard !missing.isEmpty else { return 0 }
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        // Addresses and logins stay on this Mac, also when the project is uploaded.
        let ignore = root.appendingPathComponent(".gitignore")
        if !fm.fileExists(atPath: ignore.path) { try Data("*\n".utf8).write(to: ignore, options: .withoutOverwriting) }
        let guide = root.appendingPathComponent("说明.md")
        if !fm.fileExists(atPath: guide.path) { try Data(Self.guide.utf8).write(to: guide, options: .withoutOverwriting) }
        for draft in missing {
            let title = draft.names.first ?? draft.place
            let base = title.map { "/:\\".contains($0) ? "-" : $0 }.map(String.init).joined()
            var file = root.appendingPathComponent(base + ".md"), n = 2
            while fm.fileExists(atPath: file.path) { file = root.appendingPathComponent("\(base) \(n).md"); n += 1 }
            let text = """
                # \(title)

                - 用途：
                - 状态：待确认
                - 地址：\(draft.place)
                - 登录名：\(draft.users.joined(separator: "、"))
                - 连接名：\(draft.names.joined(separator: "、"))
                - 钥匙：\(draft.keys.joined(separator: "、"))

                ## 运维记录

                """
            try Data(text.utf8).write(to: file, options: .withoutOverwriting)
        }
        return missing.count
    }

    static let guide = """
        # 设备运维

        每台设备一个文件，由平台运维负责人维护，Myteam 的「设备管理 → 设备运维」直接显示这些文件。

        - 固定项写成「- 名称：内容」：用途、状态、地址、登录名、连接名、钥匙。可以再加配置、负责人、所在位置等。
        - 地址的端口不是 22 时写成「地址:端口」，多个用「、」隔开。
        - 「运维记录」按日期写变更、故障和处理结果，分清已核实和听说的。
        - 不要写密码、私钥或令牌。它们加密存在 Myteam 里，面板会按地址自动配到这张卡片上。

        """
}

public extension Workspace {
    /// Whoever runs the machines: a specialist before the head of the department.
    var deviceKeeper: Role? {
        let fit = active.filter { role in !TeamResource.Topic.matches(([role.title, role.responsibility] + role.keywords).joined(separator: " ")).filter { $0 == .compute || $0 == .network }.isEmpty }
        return fit.first { $0.title.contains("运维") } ?? fit.first { lead(of: $0) != nil } ?? fit.first
    }

    /// Where the cards are and how to keep them. The files themselves are read by the member when needed.
    func deviceBackground(for role: Role, task: String) -> String {
        guard let keeper = deviceKeeper, let folder = roles[keeper]?.directory, roles[role]?.directory == folder,
              role == keeper || role == lead(of: keeper) || TeamResource.Topic.matches(task).contains(where: { $0 == .compute || $0 == .device || $0 == .network }),
              FileManager.default.fileExists(atPath: folder + "/" + DeviceCard.folder) else { return "" }
        let own = role == keeper ? "你负责维护这些卡片：设备有变化时更新用途、状态、配置和运维记录，格式见其中的「说明.md」。" : "卡片由\(keeper.title)维护，需要改动时告诉 TA。"
        return "\n【设备运维卡片】设备资料在项目的「\(DeviceCard.folder)」文件夹，每台一个文件，用到设备时先读对应的卡片。\(own)密码和私钥加密存在 Myteam 里，你看不到，也不要向用户索要、猜测或写进文件；本轮提供 myteam_ssh 时直接用它连接用户指定的目标，以实测为准。没有该工具时，技术员工可在通知中申请设备检查。\n"
    }
}
