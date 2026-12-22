import MyteamAssets
import Foundation
import MyteamCore

/// Links the studio to the files the project already has: finished films,
/// scripts, narration and storyboards are picked up where they are.
extension StudioSession {
    private var folderKey: String { draft.project?.uuidString ?? "" }

    /// Folders chosen in the studio, then the project's local folders, then the team's working folders.
    var promoFolders: [URL] {
        var paths = store.business.studioFolders?[folderKey] ?? []
        if let project = draft.project {
            paths += (store.business.projectFiles ?? []).filter { $0.initiative == project || $0.id == project }.flatMap { $0.localFolders ?? [] }
        }
        if paths.isEmpty {
            paths += store.workspace.roles.values.compactMap(\.directory).sorted()
        }
        var seen = Set<String>()
        return paths.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0).standardizedFileURL }.filter { seen.insert($0.path).inserted }
    }

    var promoFiles: [PromoFile] { promo.flatMap(\.files) }
    func promoMatching(_ roles: PromoFile.Role...) -> [PromoFile] { promoFiles.filter { roles.contains($0.role) } }

    /// Runs off the main thread; only publishes when something changed.
    /// Same one-minute rhythm as the background session index: new promo files show up on their own.
    /// The page opens first, so a quick visit never scans; a scan under a minute old is reused.
    func keepPromoFresh() async {
        guard store.activePage == .studio else { return }
        let fresh = promoScannedAt.map { -$0.timeIntervalSinceNow } ?? .infinity
        let wait = fresh < 60 && promoSource == promoFolders.map(\.path) ? 60 - fresh : 1
        do { try await Task.sleep(for: .seconds(wait)) } catch { return }
        while !Task.isCancelled {
            await rescanPromo()
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
        }
    }

    func rescanPromo() async {
        let folders = promoFolders
        let works = await Task.detached(priority: .utility) { ProjectPromo.scan(folders) }.value
        let signature = ProjectPromo.signature(works)
        // Only a rescan of the same folders reports new files; switching projects is not "new".
        let same = promoScanned && promoSource == folders.map(\.path)
        let added = same ? Set(works.flatMap(\.files).map(\.id)).subtracting(promoFiles.map(\.id)).count : 0
        promoSource = folders.map(\.path)
        promoScanned = true
        promoScannedAt = Date()
        guard signature != promoSignature else { return }
        promoSignature = signature
        promo = works
        if added > 0, status.isEmpty { status = "已自动收录 \(added) 个新宣传文件。" }
    }

    func linkFolder(_ url: URL) {
        let path = url.standardizedFileURL.path
        do {
            try store.updateBusiness { book in
                var all = book.studioFolders ?? [:]
                var list = all[folderKey] ?? []
                if !list.contains(path) { list.append(path) }
                all[folderKey] = list
                book.studioFolders = all
            }
            promoSignature = 0
            status = "已关联 \(url.lastPathComponent)，正在扫描宣传素材…"
            Task { await rescanPromo() }
        } catch { status = error.localizedDescription }
    }

    /// Copy one project file into the studio library and attach it to the current draft.
    func usePromo(_ file: PromoFile, as kind: StudioAsset.Kind) {
        guard !frozen else { status = "当前为已发布内容，请先新建作品。"; return }
        guard FileManager.default.fileExists(atPath: file.url.path) else { status = "\(file.name) 已移动或删除。"; return }
        if kind == .film, file.url.pathExtension.lowercased() != "mp4" { status = "成片须为 MP4，可把它作为素材或参考风格。"; return }
        if kind == .voice {
            // Narration from the project brings its own subtitles when they sit beside it.
            let srt = promoFiles.first { $0.work == file.work && $0.version == file.version && $0.url.pathExtension.lowercased() == "srt" }
            draft.narrationSRT = srt.flatMap { try? String(contentsOf: $0.url, encoding: .utf8) }
        }
        importFiles([file.url], as: kind)
    }

    /// Bring a project script, caption or subtitle into the draft without discarding what is there.
    func quote(_ file: PromoFile) {
        guard !frozen else { return }
        do {
            let text = try ProjectPromo.text(file)
            guard !text.isEmpty else { status = "\(file.name) 是空文件。"; return }
            if file.role == .caption {
                draft.caption = draft.caption.isEmpty ? text : draft.caption + "\n\n" + text
            } else {
                draft.script = draft.script.isEmpty ? text : draft.script + "\n\n" + text
            }
            writing = true
            status = "已引用 \(file.work) \(file.version) · \(file.name)。"
        } catch { status = error.localizedDescription }
    }
}
