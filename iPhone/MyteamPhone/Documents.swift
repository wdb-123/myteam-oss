import SwiftUI
import PDFKit
import QuickLook

// Same artwork files and sprite coordinates as Portrait on the Mac.
@MainActor enum PhonePortrait {
    private static var cache: [Int:(image: UIImage, uri: String)] = [:]
    static func get(_ index: Int?) -> (image: UIImage, uri: String)? {
        guard let index, (0...18).contains(index) else { return nil }
        if let saved = cache[index] { return saved }
        let names = ["gengar", "chikorita", "pikachu", "charizard", "blastoise", "psyduck", "meowth"]
        guard let source = UIImage(named: index < 12 ? "role-art" : names[index - 12]) else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: CGSize(width: 96, height: 96), format: format).image { _ in
            if index < 12 {
                let ys: [CGFloat] = [73,226,374,521,665,808]
                let scale: CGFloat = 96 / 106
                source.draw(in: CGRect(x: (index < 6 ? -21 : -1191) * scale, y: -ys[index % 6] * scale,
                                       width: 1585 * scale, height: 992 * scale))
            } else {
                let scale = 96 / max(source.size.width, source.size.height)
                let w = source.size.width * scale, h = source.size.height * scale
                source.draw(in: CGRect(x: (96 - w)/2, y: (96 - h)/2, width: w, height: h))
            }
        }
        guard let png = image.pngData() else { return nil }
        cache[index] = (image, "data:image/png;base64," + png.base64EncodedString())
        return cache[index]
    }
}

struct Avatar: View {
    @Environment(PhoneModel.self) private var model
    let id: String
    let edge: CGFloat
    var fallback: Int? = nil
    var body: some View {
        Group {
            if id.isEmpty { Image("Brand").resizable() }
            else if let portrait = PhonePortrait.get(model.members.first { $0.id == id }?.avatar ?? fallback) {
                Image(uiImage: portrait.image).resizable()
            } else { Image(systemName: "person.crop.circle").resizable().foregroundStyle(Color.fine) }
        }.scaledToFit().frame(width: edge, height: edge)
            .clipShape(RoundedRectangle(cornerRadius: 8)).accessibilityHidden(true)
    }
}

struct LibraryView: View {
    @State private var search = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.fine)
                TextField("搜索标题、作者或 arXiv 编号", text: $search).submitLabel(.search)
                    .onSubmit { UIApplication.shared.endTyping() }
                if !search.isEmpty {
                    Button("清空", systemImage: "xmark.circle.fill") { search = "" }.labelStyle(.iconOnly)
                }
            }.padding(11).background(Color.tan.opacity(0.30), in: RoundedRectangle(cornerRadius: 13))
                .padding(.horizontal).padding(.top, 10)
            PaperLibrary(search: search)
        }
    }
}

/// One search box, then the papers on this iPhone and the Mac library grouped by topic.
/// Tapping a row opens its Chinese 解读, else the PDF, else downloads it. The rest sits behind a long press.
struct PaperLibrary: View {
    @Environment(PhoneModel.self) private var model
    let search: String
    @State private var folded: Set<String> = []
    @State private var syncing = false
    @State private var failure = ""
    @State private var retry = 0
    @State private var removing: SavedPaper?

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
    private func matches(_ row: RemotePacket.Item) -> Bool {
        query.isEmpty || [row.x, PhoneModel.plainTitle(row.x), row.paperAuthor ?? "", row.who ?? "", row.paperTopic ?? "",
                          model.hasReading(row.id) ? "解读" : ""].joined(separator: " ").lowercased().contains(query)
    }
    private func row(for paper: SavedPaper) -> RemotePacket.Item {
        if let known = model.catalogRow(paper.id) { return known }
        var row = RemotePacket.Item(id: paper.id, r: paper.chinese ? "中文译本" : "阅读 PDF", who: paper.who, x: paper.title)
        row.paperAuthor = paper.author
        row.paperTopic = paper.topic
        return row
    }

    var body: some View {
        let saved = model.shelf.sorted { $0.saved > $1.saved }.map { (row(for: $0), $0) }.filter { matches($0.0) }
        let local = Set(model.shelf.map(\.id))
        let rest = model.paperCatalog.filter { !local.contains($0.id) && matches($0) && (model.online || model.savedReadings.contains($0.id)) }
        let groups = Dictionary(grouping: rest) { $0.paperTopic ?? "未分类" }.sorted { $0.value.count > $1.value.count }
        let shown = saved.count + rest.count
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if syncing {
                    Text(model.paperCatalog.isEmpty ? "正在读取文献目录…" : "正在与 Mac 同步…").font(.footnote).foregroundStyle(Color.fine).padding(.top, 10)
                }
                section("已下载", count: saved.count) {
                    ForEach(saved, id: \.0.id) { item in paperRow(item.0, local: item.1) }
                }
                ForEach(groups, id: \.key) { group in
                    section(group.key, count: group.value.count) {
                        ForEach(group.value, id: \.id) { paperRow($0, local: nil) }
                    }
                }
                Group {
                    if !failure.isEmpty && !syncing { VStack { Text(failure); Button("重试") { retry += 1 } } }
                    else if !model.online { Text(shown > 0 ? "Mac 离线，只显示已下载的论文和读过的解读。" : "Mac 离线，还没有下载的论文。") }
                    else if shown == 0 && !syncing { Text(query.isEmpty ? "Mac 文献库暂无可阅读的论文" : "没有匹配的论文") }
                }.foregroundStyle(Color.fine).frame(maxWidth: .infinity).padding(.vertical, 28)
                if shown > 0 {
                    Text("点论文先看中文解读，没有解读时打开 PDF。长按可 AI 解读、下载、另存或移除。")
                        .font(.footnote).foregroundStyle(Color.fine).padding(.bottom, 30)
                }
            }.padding(.horizontal)
        }
        .scrollDismissesKeyboard(.immediately)
        .refreshable { retry += 1 }
        .confirmationDialog("移除本地下载？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("移除", role: .destructive) { if let removing { model.removeSaved(removing.id) } }
        } message: { Text("仅移除 iPhone 里这份文件，Mac 原件保留。") }
        .task(id: "\(model.online)-\(retry)") {
            guard model.online else { syncing = false; return }
            syncing = true
            failure = ""
            do { try await model.refreshPaperCatalog() }
            catch { if !Task.isCancelled { failure = error.localizedDescription } }
            syncing = false
        }
    }

    @ViewBuilder private func section<Rows: View>(_ name: String, count: Int, @ViewBuilder rows: () -> Rows) -> some View {
        if count > 0 {
            let open = !folded.contains(name) || !query.isEmpty
            Button {
                if !folded.insert(name).inserted { folded.remove(name) }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption.bold()).frame(width: 15)
                    Text(name).font(.subheadline.weight(.semibold))
                    Spacer()
                    Text(String(count)).monospacedDigit().font(.footnote)
                }.foregroundStyle(Color.fine).frame(minHeight: 44).contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.top, 8)
            if open { rows() }
        }
    }

    private func open(_ row: RemotePacket.Item, local: SavedPaper?) {
        UIApplication.shared.endTyping()
        let ev = PhoneModel.paperEv(row.id)
        if model.hasReading(row.id) || model.study(for: ev) != nil || local != nil {
            model.preview = .init(id: row.id, title: row.x)
        } else if model.downloading(row.id) == nil {
            model.download(row)
        }
    }

    private func meta(_ row: RemotePacket.Item, local: SavedPaper?) -> String {
        if let error = model.downloadErrors[row.id], local == nil, !model.hasReading(row.id) {
            return error.trimmingCharacters(in: CharacterSet(charactersIn: "。.")) + "，点按重试"
        }
        if let local {
            return [local.chinese ? "中文译本" : row.paperAuthor, ByteCountFormatter.string(fromByteCount: Int64(local.size), countStyle: .file)]
                .compactMap { $0 }.joined(separator: " · ")
        }
        return [row.paperAuthor, row.who == "Mac 文献库" ? nil : row.who].compactMap { $0 }.joined(separator: " · ")
    }

    private func paperRow(_ row: RemotePacket.Item, local: SavedPaper?) -> some View {
        let ev = PhoneModel.paperEv(row.id)
        let reading = model.hasReading(row.id)
        let writing = !row.id.hasPrefix("paper-zh-") && model.study(for: ev) != nil
        let job = model.downloading(row.id)
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { open(row, local: local) } label: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(PhoneModel.plainTitle(row.x)).font(.body.weight(.medium)).lineSpacing(3).lineLimit(3)
                            .multilineTextAlignment(.leading)
                        HStack(spacing: 6) {
                            if reading || writing {
                                Text(writing ? "解读中" : "解读").font(.caption2.bold()).padding(.horizontal, 5).padding(.vertical, 1)
                                    .foregroundStyle(writing ? Color.fine : Color.paper)
                                    .background(writing ? Color.tan : Color.ink, in: RoundedRectangle(cornerRadius: 4))
                            }
                            Text(meta(row, local: local)).font(.footnote).foregroundStyle(Color.fine).lineLimit(1)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
                if let job {
                    Button { model.cancelDownload(row.id) } label: { Ring(fraction: job.fraction, waiting: !job.started) }
                        .buttonStyle(.plain).accessibilityLabel(job.started ? "下载中，点按取消" : "排队中，点按取消")
                } else {
                    Text(reading ? "阅读" : local != nil ? "打开" : model.downloadErrors[row.id] != nil ? "重试" : "下载")
                        .font(.footnote.weight(.semibold)).foregroundStyle(Color.fine)
                }
            }.padding(.vertical, 13)
            .contextMenu { menu(row, local: local, reading: reading, writing: writing) }
            Divider().opacity(0.55)
        }
    }

    @ViewBuilder private func menu(_ row: RemotePacket.Item, local: SavedPaper?, reading: Bool, writing: Bool) -> some View {
        let chinese = row.id.hasPrefix("paper-zh-")
        if reading { Button("看中文解读", systemImage: "doc.text") { model.preview = .init(id: row.id, title: row.x) } }
        if writing { Button("看解读进度", systemImage: "hourglass") { model.preview = .init(id: row.id, title: row.x) } }
        else if !chinese && model.online {
            Button(reading ? "重新解读" : "AI 解读", systemImage: "sparkles") {
                model.startReading(row, again: reading)
                model.preview = .init(id: row.id, title: row.x)
            }
        }
        if let local {
            Button(reading ? "打开 PDF 原文" : "打开", systemImage: "doc.richtext") { model.preview = .init(id: local.id, title: local.title) }
            ShareLink(item: PaperShelf.url(local.file), preview: SharePreview(PhoneModel.plainTitle(local.title))) {
                Label("另存到 iPhone", systemImage: "square.and.arrow.up")
            }
            if model.online { Button("重新下载", systemImage: "arrow.clockwise") { model.download(row) } }
            Button("移除下载", systemImage: "trash", role: .destructive) { removing = local }
        } else if model.online && model.downloading(row.id) == nil {
            Button("下载", systemImage: "arrow.down.circle") { model.download(row) }
        }
    }
}

private struct Ring: View {
    let fraction: Double
    let waiting: Bool
    var body: some View {
        ZStack {
            Circle().stroke(Color.tan, lineWidth: 2.5)
            if waiting {
                ProgressView().controlSize(.mini)
            } else {
                Circle().trim(from: 0, to: max(0.03, fraction)).stroke(Color.ink, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            Image(systemName: "stop.fill").font(.system(size: 7)).foregroundStyle(Color.ink)
        }.frame(width: 26, height: 26).frame(width: 44, height: 44).contentShape(Rectangle())
    }
}

struct DocumentView: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: PhoneModel.Preview
    @State private var report: PhoneModel.Content?
    @State private var attachment: Int?
    @State private var original: PhoneModel.Content?
    @State private var progress = 0.0
    @State private var failure = ""
    @State private var retry = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                if attachment != nil {
                    Button("返回报告", systemImage: "chevron.left") { attachment = nil }.labelStyle(.iconOnly).frame(width: 44, height: 44)
                }
                Text(original?.name ?? target.title).font(.headline).lineLimit(1)
                Spacer()
                Button("完成") { dismiss() }.frame(minHeight: 44)
            }.padding(.horizontal).padding(.top, 10)
            Divider()
            if !failure.isEmpty {
                Spacer()
                Text(failure).padding()
                Button("重新读取") { retry += 1 }
                Spacer()
            } else if let attachment, let original {
                let ext = ((original.name ?? "") as NSString).pathExtension.lowercased()
                if ext == "pdf" {
                    PDFReader(data: original.data)
                } else if ["md","markdown"].contains(ext) {
                    transcript(original, id: String(attachment))
                } else {
                    OfficeReader(content: original)
                }
            } else if attachment == nil, let report {
                if !report.attachments.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 20) {
                            ForEach(report.attachments.indices, id: \.self) { i in
                                Button { attachment = i } label: {
                                    Label(report.attachments[i], systemImage: "paperclip").lineLimit(1)
                                        .frame(minHeight: 44)
                                }
                            }
                        }.padding(.horizontal)
                    }.fixedSize(horizontal: false, vertical: true)
                    Divider()
                }
                transcript(report, id: target.id)
            } else {
                Spacer()
                ProgressView(value: progress) { Text("从 Mac 读取…") }.padding(40)
                Spacer()
            }
        }
        .background(Color.paper.ignoresSafeArea()).foregroundStyle(Color.ink)
        .presentationDragIndicator(.visible)
        .task(id: "\(attachment ?? -1)-\(retry)-\(model.online)") {
            failure = ""
            progress = 0
            original = nil
            if attachment == nil && report != nil { return }
            if !model.online, attachment == nil, let cached = model.lastReport, cached.id == target.id {
                report = cached.content
                return
            }
            guard model.online else { failure = "这份资料保存在 Mac 上，请连接后重试。"; return }
            do {
                let result = try await model.document(target.id, attachment: attachment) { progress = $0 }
                try Task.checkCancellation()
                if attachment == nil { report = result } else { original = result }
            } catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }

    private func transcript(_ content: PhoneModel.Content, id: String) -> some View {
        Transcript(model: model, report: .init(id: id, r: "report", x: String(decoding: content.data, as: UTF8.self))).id(id)
    }
}


/// Only the current and nearby pages are held, scoped to this sheet.
struct PhonePaperReader: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: PhoneModel.Preview
    @State private var page = 0
    @State private var count = 0
    @State private var preview: [Int: PhoneModel.Content] = [:]
    @State private var progress = 0.0
    @State private var failure = ""
    @State private var retry = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(target.title).font(.subheadline.weight(.semibold)).lineLimit(2)
                Spacer()
                Button("完成") { dismiss() }.frame(minHeight: 44)
            }.padding(.horizontal).padding(.vertical, 6)
            Divider()
            if let content = preview[page] {
                PDFReader(data: content.data, picture: content.name == "page.jpg").id(page)
            } else if !model.online {
                Spacer()
                Text("请在 Mac 上打开 Myteam。连接后会自动继续。")
                    .foregroundStyle(Color.fine).padding()
                Spacer()
            } else if !failure.isEmpty {
                Spacer()
                Text(failure).multilineTextAlignment(.center).padding()
                Button("重新读取") { retry += 1 }
                Spacer()
            } else {
                Spacer()
                VStack(spacing: 12) {
                    if progress == 0 { ProgressView() }
                    else { ProgressView(value: progress) }
                    Text(progress > 0 ? "第 \(page + 1) 页 · \(Int(progress * 100))%" : "正在从 Mac 读取第 \(page + 1) 页")
                    Text("原件保存在 Mac 文献库").font(.footnote).foregroundStyle(Color.fine)
                }.padding(30)
                Spacer()
            }
            if count > 0 {
                Divider()
                HStack {
                    Button { page -= 1 } label: { Label("上一页", systemImage: "chevron.left") }
                        .disabled(page == 0)
                    Spacer()
                    Menu {
                        Picker("跳到", selection: $page) {
                            ForEach(0..<count, id: \.self) { i in Text("第 \(i + 1) 页").tag(i) }
                        }
                    } label: { Text("\(page + 1) / \(count)").monospacedDigit() }
                    Spacer()
                    Button { page += 1 } label: { HStack { Text("下一页"); Image(systemName: "chevron.right") } }
                        .disabled(page + 1 >= count)
                }.frame(minHeight: 48).padding(.horizontal)
            }
        }
        .background(Color.paper.ignoresSafeArea()).foregroundStyle(Color.ink)
        .task(id: "\(page)-\(model.online)-\(retry)") {
            let index = page
            failure = ""
            progress = 0
            guard preview[index] == nil, model.online else { return }
            do {
                let content = try await model.document(target.id, page: index) { amount in
                    if page == index && !Task.isCancelled { progress = amount }
                }
                try Task.checkCancellation()
                guard page == index else { return }
                // Earlier hosts return a complete PDF; PDFKit scrolls it normally.
                if let pages = content.paperPages {
                    guard pages > index else { throw ClientError("该页已不存在，请重新打开文献。") }
                    count = pages
                }
                preview = preview.filter { abs($0.key - index) <= 1 }
                preview[index] = content
            } catch {
                if !Task.isCancelled, page == index { failure = error.localizedDescription }
            }
        }
    }
}

private struct PDFReader: UIViewRepresentable {

    let data: Data
    var picture = false
    func makeUIView(context: Context) -> PDFView {
        let view = PDFView()
        view.backgroundColor = UIColor(Color.paper)
        view.displayMode = .singlePageContinuous
        if picture, let image = UIImage(data: data), let page = PDFPage(image: image) {
            let pdf = PDFDocument()
            pdf.insert(page, at: 0)
            view.document = pdf
        } else { view.document = PDFDocument(data: data) }
        view.autoScales = true
        if view.document?.pageCount ?? 0 == 0 {
            let label = UILabel()
            label.text = "无法预览此 PDF，请在 Mac 检查原件。"
            label.sizeToFit()
            view.addSubview(label)
        }
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {}
}

// Quick Look needs a file URL. Own only this per-preview directory, never the
// user's documents. A cold start also clears remnants from an interrupted preview.
struct OfficeReader: View {
    let content: PhoneModel.Content
    @State private var file: URL?
    @Environment(\.scenePhase) private var phase
    @State private var problem = ""
    static var root: URL { FileManager.default.temporaryDirectory.appendingPathComponent("MyteamPreviews", isDirectory: true) }
    static func clearInterruptedPreviews() { try? FileManager.default.removeItem(at: root) }

    var body: some View {
        Group {
            if let file { QuickLookView(url: file) }
            else { Text(problem).padding(); Spacer() }
        }.onDisappear { removePreview() }
        .task(id: phase) {
            if phase == .background { removePreview(); return }
            guard phase == .active && file == nil else { return }
            let folder = Self.root.appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                let ext = ((content.name ?? "") as NSString).pathExtension.lowercased()
                guard ["doc","docx","xls","xlsx","csv"].contains(ext) else { throw ClientError("不支持此文件格式。") }
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let url = folder.appendingPathComponent("原件." + ext)
                try content.data.write(to: url, options: [.atomic, .completeFileProtection])
                guard QLPreviewController.canPreview(url as NSURL) else { throw ClientError("此文件需要在 Mac 上查看。") }
                file = url
            } catch {
                try? FileManager.default.removeItem(at: folder)
                problem = error.localizedDescription
            }
        }
    }

    private func removePreview() {
        if let file { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        file = nil
        // rmdir succeeds only if no other preview is using the directory.
        _ = rmdir(Self.root.path)
    }
}

private struct QuickLookView: UIViewControllerRepresentable {
    let url: URL
    final class Source: NSObject, QLPreviewControllerDataSource {
        let url: URL
        init(_ url: URL) { self.url = url }
        func numberOfPreviewItems(in controller: QLPreviewController) -> Int { 1 }
        func previewController(_ controller: QLPreviewController, previewItemAt index: Int) -> QLPreviewItem { url as NSURL }
    }
    func makeCoordinator() -> Source { Source(url) }
    func makeUIViewController(context: Context) -> QLPreviewController {
        let controller = QLPreviewController()
        controller.dataSource = context.coordinator
        return controller
    }
    func updateUIViewController(_ controller: QLPreviewController, context: Context) {}
}
