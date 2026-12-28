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
    @Environment(PhoneModel.self) private var model
    @State private var literature = false
    @State private var search = ""
    @State private var entries: [RemotePacket.Item] = []
    @State private var after: String?
    @State private var more = false
    @State private var loading = false
    @State private var failure = ""
    @State private var retry = 0
    @State private var refreshed = 0
    @State private var folded: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            Picker("资料类型", selection: $literature) {
                Text("报告与文件").tag(false)
                Text("文献").tag(true)
            }.pickerStyle(.segmented).padding(.horizontal).padding(.top, 10)
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(Color.fine)
                TextField(literature ? "搜索论文、作者或 arXiv 编号" : "搜索报告、员工或日期", text: $search).submitLabel(.search)
                    .onSubmit { UIApplication.shared.endTyping() }
                if !search.isEmpty {
                    Button("清空", systemImage: "xmark.circle.fill") { search = "" }.labelStyle(.iconOnly)
                }
            }.padding(11).background(Color.tan.opacity(0.30), in: RoundedRectangle(cornerRadius: 13))
                .padding(.horizontal).padding(.top, 12)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    HStack {
                        Text(search.isEmpty ? (literature ? "文献库" : "最近资料") : "搜索结果").font(.headline)
                        Spacer()
                        if !entries.isEmpty {
                            Text("\(entries.count)\(more ? "+" : "") 份").font(.footnote).foregroundStyle(Color.fine)
                        }
                    }.padding(.top, 21).padding(.bottom, 5)
                    if literature {
                        ForEach(PhoneModel.paperGroups(entries)) { group in
                            Section {
                                if !folded.contains(group.id) {
                                    rows(group.papers)
                                }
                            } header: {
                                Button {
                                    if !folded.insert(group.id).inserted { folded.remove(group.id) }
                                } label: {
                                    HStack(spacing: 8) {
                                        Image(systemName: folded.contains(group.id) ? "chevron.right" : "chevron.down")
                                            .font(.caption.bold()).frame(width: 15)
                                        Text(group.id).font(.subheadline.weight(.semibold))
                                        Spacer()
                                        Text(String(group.papers.count)).monospacedDigit().font(.footnote)
                                    }.foregroundStyle(Color.fine).frame(minHeight: 44).contentShape(Rectangle())
                                }.buttonStyle(.plain)
                            }
                        }
                    } else { rows(entries) }
                    Group {
                        if !model.online { Text("Mac 离线，只显示上次读取的资料。") }
                        else if loading { ProgressView("正在读取资料…") }
                        else if !failure.isEmpty {
                            VStack { Text(failure); Button("重试") { retry += 1 } }
                        } else if entries.isEmpty { Text(search.isEmpty ? (literature ? "暂无 PDF 或可下载的 arXiv 论文" : "暂无报告或文件") : "没有匹配的资料") }
                        else if more { Button("查看更多") { after = entries.last?.id } }
                    }.frame(maxWidth: .infinity).padding(.vertical, 28)
                }.padding(.horizontal)
            }.scrollDismissesKeyboard(.immediately).refreshable { after = nil; retry += 1 }
        }
        .onChange(of: literature) { search = ""; after = nil; entries = []; more = false; failure = "" }
        .onChange(of: search) { after = nil; entries = []; folded.removeAll(); more = false }
        .onChange(of: model.preview?.id) { old, current in
            if literature, current == nil, old?.hasPrefix("paper-") == true { after = nil; retry += 1 }
        }
        .onChange(of: model.online) { after = nil }
        .task(id: "\(literature)-\(model.online)-\(retry)-\(after ?? "")-\(search)") {
            let force = refreshed != retry
            refreshed = retry
            if !literature, let cached = model.firstPage, after == nil, search.isEmpty || !model.online {
                entries = (cached.items ?? []).filter { search.isEmpty || ($0.x + ($0.who ?? "") + $0.r).localizedCaseInsensitiveContains(search) }
                more = cached.more == true
                if !force && model.recent(cached) { loading = false; return }
            }
            guard model.online else { loading = false; return }
            loading = true
            failure = ""
            do {
                if !search.isEmpty && after == nil { try await Task.sleep(for: .milliseconds(350)) }
                let initial = after == nil
                if literature {
                    let page = try await model.paperList(search, after: after)
                    try Task.checkCancellation()
                    var seen = Set(initial ? [] : entries.map(\.id))
                    entries = (initial ? [] : entries) + page.items.filter { seen.insert($0.id).inserted }
                    more = page.more
                } else {
                    let page = try await model.catalog(search, after: after)
                    try Task.checkCancellation()
                    entries = (initial ? [] : entries) + (page.items ?? [])
                    more = page.more == true
                }
            } catch {
                guard !Task.isCancelled else { return }
                failure = error.localizedDescription
            }
            loading = false
        }
    }

    private func rows(_ items: [RemotePacket.Item]) -> some View {
        ForEach(items, id: \.id) { entry in
            Button {
                UIApplication.shared.endTyping()
                model.preview = .init(id: entry.id, title: entry.x)
            } label: {
                HStack(spacing: 12) {
                    if !literature { Avatar(id: entry.m ?? "", edge: 36, fallback: entry.avatar) }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(entry.x).font(.body.weight(.medium)).lineSpacing(3).lineLimit(literature ? 3 : 2).multilineTextAlignment(.leading)
                        Text([entry.paperAuthor ?? "", entry.who ?? "", literature ? (entry.r == "下载并阅读" ? "存到 Mac 并阅读" : "已存 Mac") : entry.r].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.footnote).foregroundStyle(Color.fine).multilineTextAlignment(.leading)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote).foregroundStyle(Color.fine)
                }.padding(.vertical, 15).contentShape(Rectangle())
            }.buttonStyle(.plain)
            Divider().opacity(0.55).padding(.leading, literature ? 0 : 48)
        }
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
