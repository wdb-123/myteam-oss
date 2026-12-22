import Foundation

/// Only a direct request from the operator can present the native inventory.
public extension Capability {
    var localProjects: Bool { id == "local-projects" && version == nil && stage == .ready }
    func available(to duty: String) -> Bool { localProjects || self.duty == duty }

    func localProjectQuery(_ input: String) -> String? {
        guard localProjects else { return nil }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let command = text.firstMatch(of: /^\/projects(?:\s+(.+))?$/) {
            return command.1.map(String.init) ?? ""
        }
        guard text.count <= 100 else { return nil }
        if text.wholeMatch(of: /(?:请|麻烦)?(?:帮我)?(?:查找|找出|看看|盘点|列出|扫描)?(?:一下)?(?:最近|当前|现在)?(?:还有哪些|有哪些)?(?:正在做|正在开发|在做|进行中|正在推进)的?(?:本地)?(?:产品)?项目(?:有哪些|和最新版本|的最新版本)?[？?！!。]*/) != nil { return "近期在做" }
        if let match = text.firstMatch(of: /^(?:请|麻烦)?(?:帮我)?(?:搜索|查找|找一下|找找|找到|查一下|找)\s*(?:本地|本机|电脑上)的?\s*项目[：: ]+([^，。！；？,;!?]+)$/) {
            return String(match.1).trimmingCharacters(in: .whitespaces)
        }
        if let match = text.firstMatch(of: /^(?:请|麻烦)?(?:帮我)?(?:查找|搜索|找一下|找找|找到|查一下|找)\s*(?:本地|本机|电脑上)的?\s*([a-zA-Z][a-zA-Z0-9 ._+-]{1,60})项目[？?！!。]?$/) {
            return String(match.1).trimmingCharacters(in: .whitespaces)
        }
        let compact = text.filter { !$0.isWhitespace }
        if compact.wholeMatch(of: /(?:麻烦|请)?(?:你)?(?:帮我|给我)?(?:直接)?(?:把)?(?:查找|找出|找到|找找|找下|找|搜索|搜|扫描|扫|盘点|列出|查看|看看|查|显示|整理)?(?:一下)?(?:所有|全部)?(?:的)?(?:本地|本机|电脑上|我的电脑上|这台电脑上|我的Mac上|本地磁盘上)(?:的)?(?:所有|全部|有哪些|有什么|有多少个)?(?:的)?(?:产品|代码|开发)?项目(?:有哪些|有多少个|列表|清单|找出来|列出来|都找出来|都列出来)?[？?！!。]*/) != nil { return "" }
        return nil
    }
}

public struct LocalProject: Identifiable, Sendable {
    public let directory: URL
    public let name: String
    public let markers: [String]
    public let materials: [String]
    public internal(set) var aliases = [String]()
    public internal(set) var signals = [ProductSignal]()
    public internal(set) var active = false
    public internal(set) var modified: Date?
    public internal(set) var version: ProjectVersion?
    var sessionIDs = Set<String>()
    public var id: String { directory.standardizedFileURL.path }
    public var key: String { ProductFinding.key(name) }

    public func matches(_ query: String) -> Bool {
        let terms = query.split(whereSeparator: \.isWhitespace).map { ProductFinding.key(String($0)) }.filter { !$0.isEmpty }
        var fields = [name, id, activityLabel, version?.label ?? ""]
        fields += materials + markers + aliases
        let haystack = ProductFinding.key(fields.joined(separator: " "))
        return terms.allSatisfy(haystack.contains)
    }
}

public struct LocalProjectIndex: Sendable {
    public private(set) var items: [LocalProject] = []
    public private(set) var visited = 0
    public private(set) var unreadable = 0
    public private(set) var excluded = 0
    public private(set) var roots: [URL] = []
    public private(set) var coverage = ""
    public init() {}

    mutating func finishCheck(_ results: [LocalProject], scan: ProductDiscovery) {
        items = results.sorted {
            if $0.active != $1.active { return $0.active }
            if $0.active && $0.modified != $1.modified { return ($0.modified ?? .distantPast) > ($1.modified ?? .distantPast) }
            return false
        }
        coverage = "已核对 \(scan.sessions) 个会话、\(scan.turns) 条提问和 \(scan.messages) 条工作台消息"
    }

    // An explicitly chosen folder takes precedence over its child projects.
    public func preferredDirectory(in folders: [URL]) -> LocalProject? {
        for folder in folders {
            let path = folder.standardizedFileURL.path
            if let match = items.first(where: { $0.id == path }) ??
                items.first(where: { $0.id.hasPrefix(path + "/") }) { return match }
        }
        return nil
    }

    private static let ignored: Set<String> = [
        "node_modules","bower_components","vendor","pods","carthage","deriveddata","__pycache__","site-packages",
        "venv","env","dist","build","target","out","coverage","cache","caches","tmp","temp","logs","checkpoints",
        "library","applications","trash","mnt","volumes","system","private","proc","dev","sys","lost+found"
    ]
    private static let manifests: Set<String> = [
        "package.json","pyproject.toml","setup.py","requirements.txt","cargo.toml","go.mod","package.swift",
        "pom.xml","build.gradle","build.gradle.kts","cmakelists.txt","composer.json","gemfile","pubspec.yaml",
        "project.godot","mix.exs","platformio.ini","project.toml","docker-compose.yml","compose.yaml","makefile"
    ]
    private static let projects: Set<String> = ["xcodeproj","xcworkspace","sln","csproj","uproject","kicad_pro","code-workspace"]
    private static let documents: Set<String> = ["md","txt","doc","docx","pdf","xlsx","xls","csv","pptx","pages","numbers"]
    private static let evidence = ["物料","bom","验收","技术方案","交付","立项","项目计划","项目记忆","需求文档","产品需求","项目说明","部署手册","操作手册","prd","handoff"]
    private static let generic = ["src","docs","doc","app","frontend","backend","web","client","server","center","api","mobile","ios","android","desktop","项目","文档","资料","交付文件"]

    /// Only inspect small, local manifests and the first heading of a README.
    private static func contents(_ url: URL) -> Data? {
        guard let info = try? url.resourceValues(forKeys: [.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey,.isUbiquitousItemKey]),
              info.isRegularFile == true, info.isSymbolicLink != true, info.isUbiquitousItem != true,
              let size = info.fileSize, size < 128 * 1024 else { return nil }
        return try? Data(contentsOf: url)
    }

    public static func scan(home: URL, extra: [URL] = [], working: [String] = [], sessions: [CatalogEntry] = [],
                            business: Business = Business()) throws -> Self {
        var records = [String:ProductFile]()
        for file in business.projectFiles ?? [] {
            for path in file.localFolders ?? [] { records[URL(fileURLWithPath: path).standardizedFileURL.path] = file }
        }
        var versionChildren = [String:[LocalProject]]()
        var sourceDates = [String:Date]()
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey,.isSymbolicLinkKey,.isPackageKey,.isVolumeKey]
        var result = Self()
        let home = home.standardizedFileURL
        let known = Set(sessions.compactMap { entry -> String? in
            let s = entry.session
            guard !s.remote, s.folder.hasPrefix("/"), ProjectGuess.name(s.folder) != nil else { return nil }
            return URL(fileURLWithPath: s.folder).standardizedFileURL.path
        })
        let work = Set(working.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0).standardizedFileURL.path })
        let defaults = try fm.contentsOfDirectory(at: home, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles)
        let skipTop = ["music","movies","pictures"]
        var roots = defaults.filter { url in
            let name = url.lastPathComponent.lowercased()
            return !skipTop.contains(name) && !ignored.contains(name) && (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
        // A bound employee workspace can live on a separate local volume.
        roots += work.filter { path in
            guard !path.hasPrefix(home.path + "/"), path.hasPrefix("/Volumes/") || path.hasPrefix("/Users/Shared/") else { return false }
            let volume = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeIsLocalKey])
            return volume?.volumeIsLocal == true
        }.map { URL(fileURLWithPath: $0) }
        roots += extra
        var seen = Set<String>()
        for root in roots.sorted(by: { $0.path < $1.path }) {
            let root = root.standardizedFileURL
            guard root.path != "/", root.path != home.path, !seen.contains(root.path) else { continue }
            guard root.resolvingSymlinksInPath().path == root.path,
                  let info = try? root.resourceValues(forKeys: keys), info.isDirectory == true,
                  info.isSymbolicLink != true, info.isPackage != true else { result.unreadable += 1; continue }
            result.roots.append(root)
            var stack = [root]
            while let folder = stack.popLast() {
                try Task.checkCancellation()
                let path = folder.standardizedFileURL.path
                guard seen.insert(path).inserted else { continue }
                let leaf = folder.lastPathComponent
                guard !leaf.hasPrefix("."), !ignored.contains(leaf.lowercased()),
                      !leaf.contains("敏感"), !leaf.contains("凭证"), !leaf.contains("密码"),
                      !SessionCatalog.holdsSecret(leaf) else { result.excluded += 1; continue }
                let files: [URL]
                do { files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys)) }
                catch { result.unreadable += 1; continue }
                result.visited += 1
                var markers = [String](), docs = [String]()
                var package: URL?
                var readme: URL?
                var modified: Date?
                var source = false
                let folderVersion = ProjectVersion(leaf, at: folder)
                var version = folderVersion
                var design: ProjectVersion?
                for (index, entry) in files.enumerated() {
                    if index % 256 == 0 { try Task.checkCancellation() }
                    let filename = entry.lastPathComponent
                    let lower = filename.lowercased()
                    if filename.hasPrefix(".") && ![".git",".hg",".svn"].contains(lower) { continue }
                    guard let info = try? entry.resourceValues(forKeys: keys) else { result.unreadable += 1; continue }
                    if info.isSymbolicLink == true || info.isVolume == true { result.excluded += 1; continue }
                    let ext = entry.pathExtension.lowercased()
                    if [".git",".hg",".svn"].contains(lower) { markers.append(filename) }
                    else if filename.hasPrefix("~") || lower.contains("密码") || lower.contains("凭证") { continue }
                    else if projects.contains(ext) { markers.append("." + ext) }
                    else if info.isDirectory == true {
                        if info.isPackage != true { stack.append(entry) }
                    } else {
                        let code = ["swift","py","ts","rs","go","cpp","js","blend","stl","step","3mf","scad"].contains(ext)
                        if code { source = true }
                        if (code || documents.contains(ext) || manifests.contains(lower)), !SessionCatalog.holdsSecret(filename) {
                            if let date = try? entry.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                               date > (modified ?? .distantPast) { modified = date }
                        }
                        if ["md","docx","pdf"].contains(ext),
                           let label = filename.firstMatch(of: /(?i)(?:^|[_ -])(v[0-9]{1,3}(?:[.][0-9]{1,4}){0,3})(?:设计|需求|产品说明)/),
                           !ProductFinding.unsafe(filename) {
                            if let found = ProjectVersion(String(label.1), at: entry), found.newer(than: design) { design = found }
                            docs.append(filename)
                        } else if manifests.contains(lower) {
                            markers.append(filename)
                            if lower == "package.json" { package = entry }
                        } else if ["readme","readme.md","readme.rst","readme.txt"].contains(lower) || (lower.hasPrefix("readme_") && ext == "md") {
                            if readme == nil || lower == "readme.md" { readme = entry }
                        } else if documents.contains(ext), evidence.contains(where: lower.contains) || lower.contains("设计说明") || lower.contains("质量总结") {
                            if !SessionCatalog.holdsSecret(filename) { docs.append(filename) }
                        }
                    }
                }
                if let modified, source, ["src","sources","tests","lib","app"].contains(leaf.lowercased()), markers.isEmpty {
                    let parent = folder.deletingLastPathComponent().standardizedFileURL.path
                    sourceDates[parent] = max(sourceDates[parent] ?? .distantPast, modified)
                }
                if records[path] != nil { markers.append("已关联") }
                if folderVersion != nil && (source || readme != nil) { markers.append("版本目录") }
                if known.contains(path) { markers.append("本机会话") }
                if work.contains(path) { markers.append("员工工作目录") }
                if !docs.isEmpty { markers.append("项目资料") }
                if readme != nil && (!markers.isEmpty || (source && (leaf.contains("_") || leaf.contains("-"))) || files.contains(where: { ["src","docs","scripts","tests"].contains($0.lastPathComponent) })) {
                    markers.append("README")
                }
                guard !markers.isEmpty else { continue }
                var name = ProjectGuess.name(path) ?? leaf
                var aliases = [String]()
                if let package, let data = contents(package), let json = try? JSONSerialization.jsonObject(with: data) as? [String:Any] {
                    if let value = json["version"] as? String, let found = ProjectVersion(value, at: package) { version = found }
                    if let declared = (json["name"] as? String)?.split(separator: "/").last.map(String.init),
                       ProductFinding.valid(declared), !generic.contains(declared.lowercased()) {
                        aliases.append(declared)
                        if generic.contains(name.lowercased()) { name = declared }
                    }
                }
                if generic.contains(name.lowercased()) { name = folder.deletingLastPathComponent().lastPathComponent + " " + name }
                if version == nil || version?.source == folder {
                    for path in ["Info.plist", "Support/Info.plist"] {
                        let info = folder.appendingPathComponent(path)
                        guard info.resolvingSymlinksInPath().standardizedFileURL == info.standardizedFileURL,
                              let data = contents(info),
                              let fields = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String:Any],
                              let label = fields["CFBundleShortVersionString"] as? String,
                              let value = ProjectVersion(label, at: info) else { continue }
                        version = value
                        break
                    }
                }
                if let readme, let data = contents(readme), let heading = String(decoding: data.prefix(256), as: UTF8.self).split(separator: "\n").first,
                   heading.hasPrefix("# "), !ProductFinding.unsafe(String(heading)) {
                    let title = String(heading.dropFirst(2)).trimmingCharacters(in: .whitespaces)
                    if ProductFinding.valid(title) { aliases.append(title) }
                    if let first = title.split(separator:" ").first, ProductFinding.valid(String(first)), first.contains(where: { $0.isLetter && !$0.isASCII }) {
                        aliases.append(String(first))
                    }
                }
                if let record = records[path] {
                    aliases += [name] + record.keys
                    name = record.name
                }
                var item = LocalProject(directory: folder, name: name, markers: markers.sorted(), materials: docs.sorted())
                item.modified = modified
                item.version = version ?? design
                item.aliases = Array(Set(aliases)).sorted()
                item.sessionIDs = Set(sessions.filter { !$0.session.remote && $0.session.folder == path }.map(\.id))
                if folderVersion != nil && records[path] == nil {
                    let parent = folder.deletingLastPathComponent()
                    if leaf.firstMatch(of: /(?i)^v[0-9]/) != nil {
                        versionChildren[parent.standardizedFileURL.path, default: []].append(item)
                    }
                }
                result.items.append(item)
            }
        }
        for i in result.items.indices {
            if let latest = sourceDates[result.items[i].id], latest > (result.items[i].modified ?? .distantPast) {
                result.items[i].modified = latest
            }
        }
        for (path, children) in versionChildren where seen.contains(path) {
            let parent = URL(fileURLWithPath: path)
            guard children.count > 1 || result.items.contains(where: { $0.id == path }) else { continue }
            if !result.items.contains(where: { $0.id == path }) && !roots.contains(where: { $0.standardizedFileURL.path == path }) {
                result.items.append(LocalProject(directory: parent, name: parent.lastPathComponent, markers: ["多版本工程"], materials: []))
            }
            guard let i = result.items.firstIndex(where: { $0.id == path }) else { continue }
            for child in children {
                if let v = child.version, !["package.json","Info.plist"].contains(result.items[i].version?.source.lastPathComponent ?? ""),
                   result.items[i].version?.isDocument == true || v.newer(than: result.items[i].version) { result.items[i].version = v }
                if let date = child.modified, date > (result.items[i].modified ?? .distantPast) { result.items[i].modified = date }
            }
        }
        // Summarise multiple roots of one record without assigning its children's versions to it.
        var latest: [UUID:Date] = [:]
        for item in result.items {
            if let file = records[item.id], let date = item.modified {
                latest[file.id] = max(latest[file.id] ?? .distantPast, date)
            }
        }
        for i in result.items.indices {
            if let file = records[result.items[i].id] { result.items[i].modified = latest[file.id] }
        }
        result.items.sort { a, b in
            let order = a.name.localizedStandardCompare(b.name)
            return order == .orderedSame ? a.id < b.id : order == .orderedAscending
        }
        return result
    }
}

public extension Business {
    func localFile(for item: LocalProject) -> ProductFile? {
        projectFiles?.first { $0.localFolders?.contains(item.id) == true }
    }

    /// A folder is an operator-side bookmark. Do not put the path in the team's project brief.
    @discardableResult
    mutating func collectLocalProject(_ item: LocalProject, as name: String) throws -> UUID {
        if let linked = localFile(for: item) { return linked.initiative ?? linked.id }
        let key = ProductFinding.key(name)
        let canonical = projectFiles?.first { $0.keys.contains(key) }?.name ?? name
        let id = try collectProject(canonical, summary: "", keys: [key])
        guard let index = projectFiles?.firstIndex(where: { $0.id == id }) else { throw ClientError("无法关联档案。") }
        var folders = projectFiles?[index].localFolders ?? []
        folders.append(item.id)
        projectFiles?[index].localFolders = folders
        return projectFiles?[index].initiative ?? id
    }
}
