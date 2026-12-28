import Foundation
import ImageIO
import CoreGraphics
import MyteamCore
import MyteamResearch

/// The phone supplies a record ID and an optional attachment index. Paths always
/// come from a Mac result and are resolved against its original project.
struct RemoteDocument: Sendable {
    let data: Data
    let filename: String?
    let attachments: [String]

    var paperPages: Int?

    static func read(_ url: URL, root: String, pagePreview: Bool = false) throws -> Data {
        let ext = url.pathExtension.lowercased()
        guard ["pdf","md","markdown","doc","docx","xls","xlsx","csv"].contains(ext),
              let file = ProjectLocalFile.resolve(url, in: root),
              file.pathExtension.lowercased() == ext else {
            throw ClientError("只能预览任务项目内的报告原件。")
        }
        // /var and /tmp are system aliases. Open the trusted project first,
        // then forbid symlinks on every component below its directory descriptor.
        let base = URL(fileURLWithPath: root, isDirectory: true).resolvingSymlinksInPath()
        let relative = file.pathComponents.dropFirst(base.pathComponents.count).joined(separator: "/")
        let parent = open(base.path, O_RDONLY | O_DIRECTORY)
        guard parent >= 0 else { throw ClientError("Mac 上的项目目录无法访问。") }
        defer { close(parent) }
        let fd = openat(parent, relative, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK)
        guard fd >= 0 else { throw ClientError("Mac 上的原件已移动或不可读。") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { throw ClientError("无法读取这份文件。") }
        // The larger limit applies only to the local renderer. Never put the full file on the relay.
        let limit = pagePreview ? 256 * 1024 * 1024 : RemotePacket.documentLimit
        guard info.st_size <= limit else {
            throw ClientError(pagePreview ? "这篇文献超过 256 MB，请在 Mac 查看。" : "原件超过 16 MB，请在 Mac 查看。")
        }
        guard let data = try handle.read(upToCount: limit + 1),
              data.count == info.st_size, !data.isEmpty else { throw ClientError("文件为空或正在更新，请稍后重试。") }
        return data
    }

    static func render(_ text: String, root: String?, attachment: Int?) throws -> Self {
        let links = Workspace.ReportEntry.documents(in: text).filter {
            [nil,"file","sandbox"].contains($0.scheme?.lowercased()) &&
            ["pdf","md","markdown","doc","docx","xls","xlsx","csv"].contains($0.pathExtension.lowercased())
        }.prefix(16)
        if let attachment {
            guard let root, links.indices.contains(attachment) else { throw ClientError("未找到关联原件。") }
            let url = links[attachment]
            return try Self(data: read(url, root: root), filename: url.lastPathComponent, attachments: [])
        }
        guard text.utf8.count <= RemotePacket.documentLimit else { throw ClientError("报告超过 16 MB，请在 Mac 查看。") }
        return Self(data: Data(text.utf8), filename: nil,
                    attachments: root == nil ? [] : links.map { String($0.lastPathComponent.prefix(100)) })
    }
}

extension DemoStore {
    func remoteCatalog(query: String, after: String?, literature: Bool = false) throws -> RemotePacket {
        guard live, !locked else { throw ClientError("请在 Mac 解锁 Myteam。") }
        var rows: [RemotePacket.Item] = []
        var skipping = after != nil
        let filter = String(query.prefix(100)).trimmingCharacters(in: .whitespacesAndNewlines)
        if literature {
            for paper in ResearchLibrary.filter(papers, tag: nil, query: filter) where paper.pdf != nil || paper.arxiv != nil {
                let id = "paper-" + paper.id.uuidString
                if skipping { skipping = id != after; continue }
                let subtitle = paper.arxiv.map { "arXiv " + $0 } ?? paper.employee
                var item = RemotePacket.Item(id: id, r: paper.pdf == nil ? "下载并阅读" : "阅读 PDF",
                                             who: subtitle, x: String(paper.title.prefix(240)))
                item.paperTopic = paper.topic ?? "未分类"
                item.paperAuthor = paper.authors.first.map { String($0.prefix(60)) + (paper.authors.count > 1 ? " 等" : "") }
                rows.append(item)
                if rows.count > 25 { break }
            }
            return RemotePacket("catalog", name: "papers", items: Array(rows.prefix(25)), more: rows.count > 25)
        }
        func append(_ id: String, _ title: String, _ role: Role?, _ day: String) {
            guard rows.count <= 25 else { return }
            if skipping { skipping = id != after; return }
            let owner = active.first { $0 == role } ?? role
            guard filter.isEmpty || [title, owner?.title ?? "", day].contains(where: { $0.localizedCaseInsensitiveContains(filter) }) else { return }
            rows.append(.init(id: id, r: day, m: owner?.id, who: owner?.title, x: String(title.prefix(120)), avatar: owner?.index))
        }
        for entry in reportEntries where entry.isReport {
            if rows.count > 25 { break }
            append("run-" + entry.id.uuidString, entry.title, entry.task.assignment.role, Routine.day(entry.day))
        }
        for routine in routines where routine.file != nil {
            append("saved-" + routine.id.uuidString, routine.title + " · 存档", active.first { $0.id == routine.member }, routine.fileDay ?? "")
        }
        for file in workspace.artifacts.reversed() {
            if rows.count > 25 { break }
            append("file-" + file.id, file.filename, file.role, "")
        }
        return RemotePacket("catalog", items: Array(rows.prefix(25)), more: rows.count > 25)
    }

    func remoteDocument(_ id: String, attachment: Int?, page: Int? = nil) async throws -> RemoteDocument {
        guard live, !locked else { throw ClientError("请在 Mac 解锁 Myteam。") }
        if page != nil && !id.hasPrefix("paper-") { throw ClientError("仅文献支持按页阅读。") }
        if id.hasPrefix("paper-") {
            guard attachment == nil else { throw ClientError("论文不含附件。") }
            let paper: Paper
            if id.hasPrefix("paper-arxiv-") {
                paper = try linkedPaper(String(id.dropFirst("paper-arxiv-".count)))
                updatePaperCatalog()
            } else if let existing = papers.first(where: { "paper-" + $0.id.uuidString == id }) {
                paper = existing
            } else { throw ClientError("文献不在库中，请刷新列表。") }
            let path: String
            if let pdf = paper.pdf, FileManager.default.fileExists(atPath: pdf) { path = pdf }
            else { path = try await downloadPaper(paper) }
            try Task.checkCancellation()
            guard live, !locked, path.hasPrefix("/"), papers.contains(where: { $0.id == paper.id && $0.pdf == path }) else {
                throw ClientError("这篇文献已不可用，请刷新列表。")
            }
            return try await Task.detached(priority: .userInitiated) {
                let url = URL(fileURLWithPath: path)
                guard url.pathExtension.lowercased() == "pdf" else { throw ClientError("这份原件不是 PDF。") }
                let data = try RemoteDocument.read(url, root: url.deletingLastPathComponent().path, pagePreview: page != nil)
                if let page { return try RemoteDocument.paperPreview(data, index: page) }
                guard data.starts(with: "%PDF-".utf8) else { throw ClientError("文件格式不是 PDF。") }
                return RemoteDocument(data: data, filename: url.lastPathComponent, attachments: [])
            }.value
        }
        let text: String, root: String?
        if let entry = reportEntries.first(where: { $0.isReport && "run-" + $0.id.uuidString == id }),
           let reply = workspace.taskReply(for: entry.id) {
            text = reply
            root = entry.task.record?.directory
        } else if let event = workspace.events.last(where: { $0.branchID == nil && "event-" + $0.id.uuidString == id }),
                  case let .report(_, reply, file) = event.kind {
            text = file?.fullReply(for: reply) ?? reply
            root = event.run.flatMap { run in workspace.runs.last { $0.id == run }?.directory }
        } else if let file = workspace.artifacts.first(where: { "file-" + $0.id == id }) {
            text = file.body
            root = nil
        } else if let routine = routines.first(where: { "saved-" + $0.id.uuidString == id }),
                  let path = routine.file, path.hasSuffix(".md") {
            let folder = routine.folder
            return try await Task.detached(priority: .utility) {
                let url = URL(fileURLWithPath: path)
                let data = try RemoteDocument.read(url, root: folder)
                guard let body = String(data: data, encoding: .utf8) else { throw ClientError("存档格式无法识别。") }
                return try RemoteDocument.render(body, root: folder, attachment: attachment)
            }.value
        } else { throw ClientError("未找到这份资料，请刷新列表。") }
        return try await Task.detached(priority: .utility) {
            try RemoteDocument.render(text, root: root, attachment: attachment)
        }.value
    }
}

/// Pictures and videos the phone may show for one conversation event: files the user attached,
/// or project-local media a reply links to. The phone asks by event id and index, never by path.
enum RemoteMediaSource: Sendable {
    case attachment(ChatAttachment)
    case file(URL, root: String, name: String)

    var media: RemotePacket.Media {
        switch self {
        case .attachment(let item): .init(k: item.video ? "video" : "image", name: String(item.name.prefix(100)))
        case let .file(url, _, name):
            .init(k: ChatMovie.extensions.contains(url.pathExtension.lowercased()) ? "video" : "image", name: String(name.prefix(100)))
        }
    }

    // Reuse the Mac transcript's cached interpretation of paths and copy hints.
    // The phone still receives only event-local indices within the original project.
    private static let mediaSuffix = try! NSRegularExpression(
        pattern: #"(?i)\.(?:"# + (ReplyPicture.extensions + Array(ChatMovie.extensions)).joined(separator: "|") + ")")

    @MainActor static func links(in text: String, root: String?) -> [Self] {
        guard let root, text.utf8.contains(46),
              mediaSuffix.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil else { return [] }
        var found: [Self] = [], seen = Set<String>()
        for block in ReplyDocument.parse(text).blocks {
            guard case let .media(url, title) = block.content else { continue }
            let ext = url.pathExtension.lowercased()
            guard ReplyPicture.extensions.contains(ext) || ChatMovie.extensions.contains(ext),
                  let file = ProjectLocalFile.resolve(url, in: root), seen.insert(file.path).inserted,
                  (try? file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else { continue }
            let caption = title.trimmingCharacters(in: .whitespaces)
            found.append(.file(file, root: root, name: caption.isEmpty ? file.lastPathComponent : caption))
            if found.count == RemotePacket.maxAttachments { break }
        }
        return found
    }

    /// Phone-sized copy: pictures shrink to 1600 px JPEG; videos travel as they are.
    static func load(_ source: Self, attached: ChatFile?) async throws -> RemoteDocument {
        switch source {
        case .attachment(let item):
            guard let file = attached else { throw ClientError("附件库里找不到这个文件。") }
            if let movie = file.movieData {
                guard movie.count <= RemotePacket.documentLimit else { throw ClientError("视频超过 16 MB，请在 Mac 查看。") }
                return RemoteDocument(data: movie, filename: item.name, attachments: [])
            }
            guard let picture = file.imageData else { throw ClientError("这个附件不是图片或视频。") }
            return try RemoteDocument(data: shrink(picture), filename: "picture.jpg", attachments: [])
        case let .file(url, root, _):
            return try await Task.detached(priority: .utility) {
                guard let file = ProjectLocalFile.resolve(url, in: root) else { throw ClientError("文件不在任务项目内。") }
                let video = ChatMovie.extensions.contains(file.pathExtension.lowercased())
                let limit = video ? RemotePacket.documentLimit : 40 * 1024 * 1024
                let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                guard info.isRegularFile == true, let size = info.fileSize, size > 0 else { throw ClientError("Mac 上的文件已移动或不可读。") }
                guard size <= limit else { throw ClientError(video ? "视频超过 16 MB，请在 Mac 查看。" : "图片太大，请在 Mac 查看。") }
                let data = try Data(contentsOf: file, options: .mappedIfSafe)
                if video { return RemoteDocument(data: data, filename: file.lastPathComponent, attachments: []) }
                return try RemoteDocument(data: shrink(data), filename: "picture.jpg", attachments: [])
            }.value
        }
    }

    static func shrink(_ data: Data) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 1600] as CFDictionary) else { throw ClientError("图片无法读取。") }
        let out = NSMutableData()
        guard let target = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { throw ClientError("图片无法转换。") }
        CGImageDestinationAddImage(target, image, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        guard CGImageDestinationFinalize(target) else { throw ClientError("图片无法转换。") }
        return out as Data
    }
}

extension DemoStore {
    func remoteMediaSources(_ event: GroupEvent) -> [RemoteMediaSource] {
        switch event.kind {
        case .user:
            guard let at = workspace.events.firstIndex(where: { $0.id == event.id }), at + 1 < workspace.events.count,
                  case .dispatch(let tasks) = workspace.events[at + 1].kind else { return [] }
            return (tasks.first?.attachments ?? []).filter(\.visual).prefix(RemotePacket.maxAttachments).map { .attachment($0) }
        case .report(_, let text, let file):
            let root = event.run.flatMap { run in workspace.runs.last { $0.id == run }?.directory }
            return RemoteMediaSource.links(in: file?.fullReply(for: text) ?? text, root: root)
        default:
            return []
        }
    }

    func remoteMedia(_ id: String, index: Int) async throws -> RemoteDocument {
        guard live, !locked else { throw ClientError("请在 Mac 解锁 Myteam。") }
        guard let event = workspace.events.first(where: { $0.id.uuidString == id }) else { throw ClientError("这条消息已不在对话里，请刷新。") }
        let sources = remoteMediaSources(event)
        guard sources.indices.contains(index) else { throw ClientError("没有找到这个附件，请刷新。") }
        let source = sources[index]
        var attached: ChatFile?
        if case .attachment(let item) = source { attached = try await previewFile(item) }
        return try await RemoteMediaSource.load(source, attached: attached)
    }
}
