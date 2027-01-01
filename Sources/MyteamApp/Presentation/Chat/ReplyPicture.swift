import SwiftUI
import ImageIO
import UniformTypeIdentifiers
import MyteamCore

enum ProjectLocalFile {
    nonisolated static func resolve(_ url: URL, in directory: String?) -> URL? {
        guard let directory, directory.hasPrefix("/"), url.host == nil || url.host == "",
              [nil,"file","sandbox"].contains(url.scheme?.lowercased()) else { return nil }
        let root = URL(fileURLWithPath:directory, isDirectory:true).resolvingSymlinksInPath()
        let path = url.path(percentEncoded:false)
        let candidate = URL(fileURLWithPath:path,relativeTo:root).absoluteURL
        let file = candidate.resolvingSymlinksInPath().standardizedFileURL
        let components = root.pathComponents
        guard components.count > 1, file.pathComponents.starts(with:components),
              !file.pathComponents.dropFirst(components.count).contains(where: { $0.hasPrefix(".") }) else { return nil }
        return file
    }
}

struct ReplyPicture: View {
    let source: Source
    let alt: String
    private let report: Bool
    let reuse: (() -> Void)?

    init(url: URL, directory: String?, alt: String, report: Bool = false) {
        self.report = report
        self.source = .project(url, directory)
        self.alt = alt
        self.reuse = nil
    }

    init(attachment: ChatAttachment, store: AppStore, reuse: @escaping () -> Void) {
        self.source = .attachment(attachment, store)
        self.report = false
        self.alt = "图片"
        self.reuse = reuse
        _picture = State(initialValue: Self.thumbnail(attachment, store))
    }

    // Only immutable, verified attachment previews can be reused across chat switches.
    // Project paths may change on disk. Zoom and export still request the original.
    private final class Thumbnail {
        weak var store: AppStore?
        let item: ChatAttachment
        let picture: Picture
        init(_ item: ChatAttachment, _ store: AppStore, _ picture: Picture) {
            self.item = item
            self.store = store
            self.picture = picture
        }
    }

    private static let thumbnails: NSCache<NSUUID, Thumbnail> = {
        let cache = NSCache<NSUUID, Thumbnail>()
        cache.totalCostLimit = 32 * 1024 * 1024
        cache.countLimit = 48
        return cache
    }()

    static func thumbnail(_ item: ChatAttachment, _ store: AppStore) -> Picture? {
        guard let hit = thumbnails.object(forKey: item.id as NSUUID),
              hit.store === store, hit.item == item else { return nil }
        return hit.picture
    }

    // Never use an attachment's display name as a path. Reload the verified
    // original only on demand; the scrolling view retains just a thumbnail.
    enum Source {
        case project(URL, String?)
        case attachment(ChatAttachment, AppStore)

        @MainActor func load(maxPixels: Int) async -> Picture? {
            switch self {
            case .project(let url, let directory):
                return await Task.detached {
                    ReplyPicture.load(url, directory:directory, maxPixels:maxPixels)
                }.value
            case .attachment(let item, let store):
                if maxPixels == 720, let cached = ReplyPicture.thumbnail(item, store) { return cached }
                guard let data = try? await store.previewFile(item).imageData else { return nil }
                let result: Picture? = await Task.detached {
                    guard let image = CGImageSourceCreateWithData(data as CFData,nil) else { return nil }
                    return ReplyPicture.decode(image, file:nil, maxPixels:maxPixels, data:data)
                }.value
                if maxPixels == 720, let result {
                    let bytes = result.preview.bytesPerRow * result.preview.height + (result.animation?.count ?? 0)
                    thumbnails.setObject(Thumbnail(item, store, result), forKey: item.id as NSUUID, cost: bytes)
                }
                return result
            }
        }

        @MainActor func originalData() throws -> Data {
            switch self {
            case .project(let url, let directory):
                guard let file = ReplyPicture.load(url,directory:directory)?.file else {
                    throw ClientError("图片不可用")
                }
                return try Data(contentsOf:file)
            case .attachment(let item, let store):
                guard let data = try store.attachedFile(item).imageData else {
                    throw ClientError("附件不是图片")
                }
                return data
            }
        }
    }
    @State private var picture: Picture?
    @State private var failed = false
    @State private var expanded = false
    @State private var status = ""

    struct Picture: Sendable {
        let file: URL?
        let preview: CGImage
        let animation: Data?
    }

    nonisolated static let extensions = ["png","jpg","jpeg","webp","gif","heic","tiff","tif"]

    // Older messages can outlive the employee's current project binding.
    // Never look up a bare name across unrelated projects.
    nonisolated static func imageFile(_ url: URL, directory: String?, shared: [String]? = nil) -> URL? {
        if let file = ProjectLocalFile.resolve(url, in: directory) { return file }
        let path = url.path(percentEncoded:false)
        guard path.hasPrefix("/"), url.host?.isEmpty != false, [nil,"file","sandbox"].contains(url.scheme?.lowercased()) else { return nil }
        let roots = shared ?? UserDefaults.standard.stringArray(forKey: MacProjectFiles.key) ?? []
        for root in roots where path.hasPrefix(root + "/") && MacProjectFiles.validRoot(root) {
            if let file = ProjectLocalFile.resolve(url, in: root) { return file }
        }
        return nil
    }

    // A reply is untrusted. Resolve both sides before comparing path components.
    nonisolated static func load(_ url: URL, directory: String?, maxPixels: Int = 960) -> Picture? {
        guard let file = imageFile(url, directory: directory),
              extensions.contains(file.pathExtension.lowercased()),
              let info = try? file.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),
              info.isRegularFile == true, let size = info.fileSize, size <= 32*1024*1024,
              let source = CGImageSourceCreateWithURL(file as CFURL,nil) else { return nil }
        return decode(source, file:file, maxPixels:maxPixels)
    }

    nonisolated private static func decode(_ source: CGImageSource, file: URL?, maxPixels: Int, data: Data? = nil) -> Picture? {
        guard let type = CGImageSourceGetType(source),
              [UTType.png,.jpeg,.webP,.gif,.heic,.tiff].contains(where: { $0.identifier == type as String }),
              let image = CGImageSourceCreateThumbnailAtIndex(source,0,[
                kCGImageSourceCreateThumbnailFromImageAlways:true,
                kCGImageSourceCreateThumbnailWithTransform:true,
                kCGImageSourceThumbnailMaxPixelSize:maxPixels,
                kCGImageSourceShouldCacheImmediately:true
              ] as CFDictionary) else { return nil }
        var animation: Data?
        if type as String == UTType.gif.identifier, CGImageSourceGetCount(source) > 1,
           let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? Int,
           let height = props[kCGImagePropertyPixelHeight] as? Int,
           (1...16000).contains(width), (1...16000).contains(height), width * height <= 40_000_000 {
            animation = data ?? file.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
        }
        return Picture(file:file,preview:image,animation:animation)
    }

    var body: some View {
        Group {
            if case .attachment(let item, _) = source {
                sentPhoto(item)
            } else {
                inlinePicture
            }
        }
        .task(id: reload) {
            let result = await source.load(maxPixels:report ? 1680 : reuse == nil ? 960 : 720)
            guard !Task.isCancelled else { return }
            picture = result
            failed = result == nil
        }
        .sheet(isPresented:$expanded) {
            if let picture {
                VStack {
                    HStack {
                        Text(picture.file?.lastPathComponent ?? alt).lineLimit(1)
                        Spacer()
                        controls(picture).labelStyle(.iconOnly)
                        reuseButton.labelStyle(.iconOnly)
                        if !status.isEmpty { Text(status) }
                        Button("关闭") { expanded = false }.keyboardShortcut(.cancelAction)
                    }
                    LargePicture(source:source,preview:picture.preview,animation:picture.animation)
                }.padding().frame(width:760,height:560)
            }
        }
    }

    private func sentPhoto(_ item: ChatAttachment) -> some View {
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)
        return Button { expanded = true } label: {
            Palette.page.aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let picture {
                        let ratio = CGFloat(picture.preview.width) / CGFloat(picture.preview.height)
                        ChatImage(frame: picture.preview, animation: picture.animation)
                            .aspectRatio(ratio, contentMode: .fill)
                    } else if failed {
                        Label("无法预览", systemImage: "photo.badge.exclamationmark")
                            .scaledFont(.caption).foregroundStyle(.secondary)
                    } else { ProgressView().controlSize(.small) }
                }
                .clipShape(shape)
                .overlay { shape.strokeBorder(.primary.opacity(0.12)).allowsHitTesting(false) }
                .contentShape(shape)
                .frame(maxWidth: OutgoingPhotoGrid.edge, maxHeight: OutgoingPhotoGrid.edge)
        }
        .buttonStyle(.plain)
        .disabled(picture == nil)
        .help(failed ? "附件缺失或损坏" : "点击放大，右键复制、另存或重新添加")
        .accessibilityLabel("查看图片，\(item.label)")
        .contextMenu {
            if let picture { controls(picture) }
            reuseButton
        }
        .overlay(alignment: .bottom) {
            if !expanded, !status.isEmpty {
                Text(status).scaledFont(.caption).padding(4).background(.regularMaterial, in: Capsule()).padding(5)
                    .allowsHitTesting(false)
            }
        }
        .task(id: status) {
            guard !status.isEmpty else { return }
            try? await Task.sleep(for: .seconds(2))
            if !Task.isCancelled { status = "" }
        }
    }

    @ViewBuilder private var reuseButton: some View {
        if let reuse, case .attachment(let item, let store) = source {
            Button("重新添加到草稿", systemImage: "plus.circle", action: reuse)
                .help("重新添加到草稿").disabled(store.attachments.contains(item))
        }
    }

    @State private var reload = 0
    private var inlinePicture: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let picture {
                let filename = picture.file?.lastPathComponent ?? alt
                Button { expanded = true } label: {
                    ChatImage(frame: picture.preview, animation: picture.animation)
                        .clipShape(RoundedRectangle(cornerRadius: 10))
                        .frame(maxWidth: min(report ? 840 : 420, CGFloat(picture.preview.width)),
                               maxHeight: min(report ? 520 : 300, CGFloat(picture.preview.height)), alignment: .leading)
                }.buttonStyle(.plain).help("点击放大").accessibilityLabel(alt.isEmpty ? "查看图片" : alt)
                HStack {
                    Text(verbatim: alt.isEmpty ? filename : alt).lineLimit(report ? nil : 1).truncationMode(.middle).help(filename)
                    Menu {
                        controls(picture)
                    } label: {
                        Label("图片操作", systemImage: "ellipsis").labelStyle(.iconOnly)
                    }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("放大、复制或另存图片")
                    if !status.isEmpty { Text(status) }
                }.scaledFont(.caption).foregroundStyle(.secondary)
            } else if failed {
                if case .project(let url, _) = source {
                    HStack {
                        Label((alt.isEmpty ? url.lastPathComponent : alt) + " · 本机未找到可预览的图片", systemImage: "photo")
                            .lineLimit(2).help(url.path(percentEncoded:false))
                        Button("重新载入") { failed = false; reload += 1 }.buttonStyle(.link)
                    }.scaledFont(.caption).foregroundStyle(.secondary)
                }
            } else { ProgressView().controlSize(.small) }
        }
    }

    @ViewBuilder private func controls(_ picture: Picture) -> some View {
        if !expanded {
            Button("放大", systemImage:"arrow.up.left.and.arrow.down.right") { expanded = true }
                .help("放大")
        }
        Button("复制", systemImage:"doc.on.doc") {
            if let data = picture.animation {
                let board = NSPasteboard.general
                board.clearContents()
                status = board.setData(data, forType: .init(UTType.gif.identifier)) ? "已复制" : "复制失败"
                return
            }
            Task {
                guard let image = await source.load(maxPixels:4096) else { status = "图片不可用"; return }
                let board = NSPasteboard.general
                board.clearContents()
                status = board.writeObjects([NSImage(cgImage:image.preview,size:.zero)]) ? "已复制" : "复制失败"
            }
        }.help("复制图片")
        Button("另存为", systemImage:"square.and.arrow.down") {
            let panel = NSSavePanel()
            if case .attachment(let item, _) = source {
                let ext = (item.name as NSString).pathExtension.lowercased()
                panel.nameFieldStringValue = ["jpeg", "jpg", "png", "gif"].contains(ext) ? "图片." + ext : "图片"
            } else {
                panel.nameFieldStringValue = picture.file?.lastPathComponent ?? alt
            }
            guard panel.runModal() == .OK, let destination = panel.url else { return }
            do {
                try source.originalData().write(to:destination,options:.atomic)
                status = "已保存"
            } catch { status = "保存失败" }
        }.help("另存原图")
    }
}

/// The first frame supplies a stable aspect ratio during layout. AppKit plays
/// the original GIF with its own frame delays, including in the zoom viewer.
struct ChatImage: View {
    let frame: CGImage
    let animation: Data?

    var body: some View {
        Image(decorative: frame, scale: 1).resizable().scaledToFit()
            .opacity(animation == nil ? 1 : 0)
            .overlay {
                if let animation {
                    AnimatedPortrait(data: animation).allowsHitTesting(false)
                }
            }
    }
}

struct LargePicture: View {
    let source: ReplyPicture.Source
    let preview: CGImage
    let animation: Data?
    @State private var image: CGImage?
    @State private var zoom = 1.0
    var body: some View {
        GeometryReader { geo in
            ScrollView([.horizontal,.vertical]) {
                ChatImage(frame: image ?? preview, animation: animation)
                    .frame(width:geo.size.width * zoom,height:geo.size.height * zoom)
            }
        }
        HStack {
            Image(systemName:"minus.magnifyingglass")
            Slider(value:$zoom,in:1...4).frame(width:190)
            Image(systemName:"plus.magnifyingglass")
        }.task {
            if animation == nil { image = await source.load(maxPixels:4096)?.preview }
        }
    }
}
