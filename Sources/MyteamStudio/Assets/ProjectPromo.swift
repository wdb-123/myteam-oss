import Foundation
import MyteamCore

/// Promotional files that already live in a project folder. They are only
/// referenced here: a file is copied into StudioLibrary when it is used in a cut.
package struct PromoFile: Identifiable, Hashable, Sendable {
    package enum Role: String, CaseIterable, Sendable {
        case film = "成片", clip = "视频素材", voice = "配音", music = "配乐", script = "脚本", caption = "文案",
             storyboard = "分镜", cover = "封面", image = "图片"
    }
    package let url: URL
    package let role: Role
    package let work: String
    package let version: String
    package let modified: Date
    package let size: Int
    package var id: String { url.path }
    package var name: String { url.lastPathComponent }
    package var isVideo: Bool { role == .film || role == .clip }
    package var isImage: Bool { [.storyboard, .cover, .image].contains(role) }
    package var isText: Bool { role == .script || role == .caption }
}

package struct PromoVersion: Identifiable, Hashable, Sendable {
    package let name: String
    package let files: [PromoFile]
    package var id: String { name }
    package var modified: Date { files.map(\.modified).max() ?? .distantPast }
    package func matching(_ roles: PromoFile.Role...) -> [PromoFile] { files.filter { roles.contains($0.role) } }
}

package struct PromoWork: Identifiable, Hashable, Sendable {
    package let name: String
    package let folder: URL
    package let versions: [PromoVersion]
    package var id: String { folder.path + "#" + name }
    package var files: [PromoFile] { versions.flatMap(\.files) }
    package var modified: Date { versions.map(\.modified).max() ?? .distantPast }
}

package enum ProjectPromo {
    /// Conventional places for finished promotional work inside a project.
    package static let places: [(path: String, label: String?, videosOnly: Bool)] = [
        ("宣传片", nil, false), ("宣传", nil, false), ("宣发", nil, false), ("promo", nil, false), ("marketing", nil, false),
        ("website/assets", "官网", true), ("site/assets", "官网", true),
    ]
    /// Intermediate output never shown as material.
    private static let skipped: Set<String> = ["scratch", "art", "ui", "log", "logs", "tmp", "temp", "cache", "node_modules", "build", ".build", "dist", "verify", "pass", "mux", "town2"]
    /// Work folders hold frames and code; only their scripts, audio and storyboards are useful.
    private static let workshop: Set<String> = ["制作", "制作文件", "source", "sources", "project"]
    private static let videos: Set<String> = ["mp4", "mov", "m4v"]
    private static let audio: Set<String> = ["wav", "m4a", "mp3", "aac", "aiff", "aif"]
    private static let texts: Set<String> = ["md", "txt", "srt"]
    private static let images: Set<String> = ["jpg", "jpeg", "png", "gif", "heic", "webp"]
    package static let fileLimit = 4000

    package static func role(of url: URL, inWorkshop: Bool) -> PromoFile.Role? {
        let ext = url.pathExtension.lowercased()
        let name = url.deletingPathExtension().lastPathComponent.lowercased()
        func has(_ words: String...) -> Bool { words.contains { name.contains($0) } }
        if videos.contains(ext) { return inWorkshop ? .clip : .film }
        if audio.contains(ext) {
            if has("test", "试音", "band") { return nil }
            return has("music", "bgm", "配乐", "音乐", "rock") ? .music : .voice
        }
        if texts.contains(ext) {
            if name == "readme" || has("log") { return nil }
            return has("文案", "caption", "copy") ? .caption : .script
        }
        if images.contains(ext) {
            if has("分镜", "storyboard", "sheet") { return .storyboard }
            if has("封面", "cover", "preview", "poster") { return .cover }
            return inWorkshop ? nil : .image
        }
        return nil
    }

    private static func isVersion(_ name: String) -> Bool {
        name.range(of: #"^[Vv]\d+(\.\d+)?$"#, options: .regularExpression) != nil
    }

    /// Scan the conventional promo places of every folder. Safe to call off the main thread.
    package static func scan(_ folders: [URL]) -> [PromoWork] {
        let fm = FileManager.default
        var groups: [String: (folder: URL, files: [String: [PromoFile]])] = [:]
        var order: [String] = []
        var seen = Set<String>(), count = 0
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .isPackageKey, .contentModificationDateKey, .fileSizeKey]
        for folder in folders {
            for place in places {
                let base = folder.appendingPathComponent(place.path).standardizedFileURL
                guard seen.insert(base.path).inserted,
                      let info = try? base.resourceValues(forKeys: keys), info.isDirectory == true, info.isSymbolicLink != true,
                      let walk = fm.enumerator(at: base, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles, .skipsPackageDescendants])
                else { continue }
                let label = place.label ?? base.lastPathComponent
                let prefixes = [base.path, base.resolvingSymlinksInPath().path, "/private" + base.path]
                for case let url as URL in walk {
                    guard count < fileLimit, let info = try? url.resourceValues(forKeys: keys), info.isSymbolicLink != true else { continue }
                    // The enumerator may report /private/var for /var; strip whichever prefix matches.
                    let path = url.path
                    guard let prefix = prefixes.first(where: { path.hasPrefix($0 + "/") }) else { continue }
                    let parts = path.dropFirst(prefix.count + 1).split(separator: "/").map(String.init)
                    if info.isDirectory == true {
                        if skipped.contains(url.lastPathComponent.lowercased()) || parts.count > 4 || info.isPackage == true { walk.skipDescendants() }
                        continue
                    }
                    guard info.isRegularFile == true, (info.fileSize ?? 0) > 0 else { continue }
                    let folders = parts.dropLast()
                    let inWorkshop = folders.contains { workshop.contains($0.lowercased()) }
                    guard let kind = Self.role(of: url, inWorkshop: inWorkshop),
                          !place.videosOnly || kind == .film else { continue }
                    count += 1
                    // 宣传片/<作品>/<版本>/…; loose files at the top form the place's own work.
                    let work = folders.first.map { workshop.contains($0.lowercased()) ? label : $0 } ?? label
                    let rest = folders.first == nil || work == label ? Array(folders) : Array(folders.dropFirst())
                    let version = rest.first.flatMap { isVersion($0) ? $0.uppercased() : nil } ?? ""
                    let file = PromoFile(url: url, role: kind, work: work, version: version,
                                         modified: info.contentModificationDate ?? .distantPast, size: info.fileSize ?? 0)
                    let key = base.path + "#" + work
                    if groups[key] == nil { groups[key] = (base, [:]); order.append(key) }
                    groups[key]!.files[version, default: []].append(file)
                }
            }
        }
        return order.compactMap { key -> PromoWork? in
            guard let group = groups[key], let sample = group.files.values.first?.first else { return nil }
            let versions = group.files.map { name, files in
                PromoVersion(name: name, files: files.sorted { ($0.role.order, $1.modified) < ($1.role.order, $0.modified) })
            }.sorted { a, b in
                // Newest numbered version first; unversioned shared files last.
                if a.name.isEmpty != b.name.isEmpty { return !a.name.isEmpty }
                return a.name.compare(b.name, options: .numeric) == .orderedDescending
            }
            return PromoWork(name: sample.work, folder: group.folder, versions: versions)
        }.sorted { $0.modified > $1.modified }
    }

    /// Cheap change signal for the periodic rescan.
    package static func signature(_ works: [PromoWork]) -> Int {
        var hasher = Hasher()
        for file in works.flatMap(\.files) { hasher.combine(file.id); hasher.combine(file.modified); hasher.combine(file.size) }
        return hasher.finalize()
    }

    /// Read a script or caption file. Large files are refused rather than truncated silently.
    package static func text(_ file: PromoFile) throws -> String {
        guard file.isText, file.size <= 256 * 1024 else { throw ClientError("只能引用 256 KB 以内的脚本或文案。") }
        let data = try Data(contentsOf: file.url)
        guard var body = String(data: data, encoding: .utf8) else { throw ClientError("脚本不是 UTF-8 文本。") }
        if file.url.pathExtension.lowercased() == "srt" {
            // Keep the spoken lines only.
            body = body.components(separatedBy: .newlines).filter { line in
                let t = line.trimmingCharacters(in: .whitespaces)
                return !t.isEmpty && Int(t) == nil && !t.contains("-->")
            }.joined(separator: "\n")
        }
        return body.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private extension PromoFile.Role {
    var order: Int { PromoFile.Role.allCases.firstIndex(of: self) ?? 0 }
}
