import AppKit
import PDFKit
import SwiftUI
import UniformTypeIdentifiers
import MyteamCore
import MyteamResearch

/// 文献: papers members found, with their readings. Ask across them, and the research member answers in the chat.
struct ResearchPanel: View {
    let store: AppStore
    let visible: Bool
    @State private var tag: String?
    @State private var query = ""
    @State private var selected: UUID?
    @State private var question = ""
    @State private var link = ""
    @State private var note: String?
    @State private var dropping = false
    @State private var downloading: UUID?
    @State private var list = true
    @State private var collapsed = Set<String>()
    @State private var adding = false
    @State private var asking = false
    @State private var discussions: [UUID:[PaperReader.Turn]] = [:]

    var body: some View {
        let all = store.papers
        let shown = ResearchLibrary.filter(all, tag: tag, query: query)
        let current = shown.first { $0.id == selected } ?? shown.first
        let groups = Dictionary(grouping:shown) { $0.topic ?? "未分类" }
        let topics = shown.compactMap(\.topic).reduce(into:[String]()) { if !$0.contains($1) { $0.append($1) } }
            + (groups["未分类"] == nil ? [] : ["未分类"])
        HStack(spacing:0) {
            if list || current == nil {
                VStack(alignment:.leading,spacing:10) {
                    HStack(spacing:10) {
                        Text("文献库").scaledFont(.headline)
                        Text("\(all.count)").foregroundStyle(Palette.fine)
                        Spacer()
                        Button { asking.toggle() } label: { Image(systemName:"text.bubble") }
                            .help("跨文献提问").accessibilityLabel("问文献库")
                            .popover(isPresented:$asking) { askBox(all).padding(14).frame(width:450) }
                        Button { adding.toggle() } label: { Image(systemName:"plus") }
                            .help("添加链接或本地文献").accessibilityLabel("添加文献")
                            .popover(isPresented:$adding) { header(all).padding(14) }
                    }.buttonStyle(.plain).frame(height:38)
                    TextField("搜索原题、简称、作者或编号",text:$query).textFieldStyle(.roundedBorder)
                    tags(all)
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(alignment:.leading,spacing:3) {
                                ForEach(topics, id: \.self) { topic in
                                    let items = groups[topic] ?? []
                                    Section {
                                        if !collapsed.contains(topic) {
                                            ForEach(items) { paper in
                                                row(paper,selected:paper.id == current?.id).id(paper.id)
                                            }
                                        }
                                    } header: {
                                        if topics.count > 1 || topic != "未分类" {
                                            Button {
                                                if !collapsed.insert(topic).inserted { collapsed.remove(topic) }
                                            } label: {
                                                HStack(spacing:6) {
                                                    Image(systemName:collapsed.contains(topic) ? "chevron.right" : "chevron.down").frame(width:11)
                                                    Text(topic).fontWeight(.semibold)
                                                    Spacer()
                                                    Text("\(items.count)").monospacedDigit()
                                                }.scaledFont(.callout).foregroundStyle(Palette.fine)
                                                    .padding(.horizontal,7).padding(.vertical,6).contentShape(Rectangle())
                                            }.buttonStyle(.plain)
                                        }
                                    }
                                }
                            }
                            // LazyVStack can keep the old row when a metadata refresh
                            // regroups a paper under the same UUID. Invalidate only the
                            // list, keeping the reader, page and notes attached to the UUID.
                            .id(all.map { [$0.title, meta($0)] })
                            .onAppear { if let selected { proxy.scrollTo(selected,anchor:.center) } }
                        }
                        .onChange(of:selected) { _, id in if let id { proxy.scrollTo(id) } }
                    }
                    if let note {
                        HStack {
                            Text(note).foregroundStyle(Palette.fine).scaledFont(.caption)
                            Button { self.note = nil } label: { Image(systemName:"xmark") }.buttonStyle(.plain)
                        }
                    }
                }.padding(.horizontal,12).padding(.vertical,6).frame(width:298).background(Palette.tan.opacity(0.14))
                Divider()
            }
            if let current {
                PaperReader(store: store, paper: current, file: current.pdf.map { URL(fileURLWithPath:$0) }.flatMap { FileManager.default.fileExists(atPath:$0.path) ? $0 : nil },
                            list: $list, downloading: downloading, download: { download(current) },
                            remove: { store.removePaper(current.id); selected = nil },
                            discussion: Binding(get: { discussions[current.id] ?? [] }, set: { discussions[current.id] = $0 })).id(current.id)
            } else if all.isEmpty { empty }
            else { Text("没有符合条件的文献。").foregroundStyle(Palette.fine).frame(maxWidth:.infinity) }
        }
        .onChange(of: store.requestedPaper, initial: true) { _, _ in openRequested() }
        .onChange(of: visible, initial: true) { _, active in
            if active { openRequested(); store.updatePaperCatalog() }
        }
        .onChange(of: all.count) { if visible { store.updatePaperCatalog() } }
        .onChange(of: store.researchFilling) { if visible { store.updatePaperCatalog() } }
        .onChange(of: query) { collapsed.removeAll() }
        .onChange(of: tag) { collapsed.removeAll() }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 12).stroke(Palette.blue, style: StrokeStyle(lineWidth: 2, dash: [6]))
                    .overlay(Text("放下 PDF 或解读 Markdown，加入文献库").scaledFont(.headline).foregroundStyle(Palette.blue))
            }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            Task { @MainActor in
                var paths: [String] = []
                for provider in providers {
                    // Decode in the callback. Only the file path crosses into the main actor.
                    let path: String? = await withCheckedContinuation { continuation in
                        provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                            let url = (item as? URL) ?? (item as? Data).flatMap {
                                URL(dataRepresentation: $0, relativeTo: nil)
                            }
                            continuation.resume(returning: url?.isFileURL == true ? url?.path : nil)
                        }
                    }
                    if let path { paths.append(path) }
                }
                addFiles(paths)
            }
            return true
        }
    }

    private func header(_ all: [Paper]) -> some View {
        HStack(spacing: 8) {
            TextField("粘贴 arXiv / DOI 链接", text: $link).textFieldStyle(.roundedBorder).frame(width: 240)
                .onSubmit(addLink)
            Button("添加", action: addLink).buttonStyle(SoftButton()).disabled(link.trimmingCharacters(in: .whitespaces).isEmpty)
            Button("选择 PDF…", action: choosePDF).buttonStyle(SoftButton())
        }
    }

    private func askBox(_ all: [Paper]) -> some View {
        let member = store.researchMember
        let matched = question.trimmingCharacters(in: .whitespaces).isEmpty ? 0
            : ResearchLibrary.relevant(to: question, in: tag.map { t in all.filter { $0.tags.contains(t) } } ?? all).count
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                TextField("问文献库，例如：最近 VLA 在干扰物鲁棒性上有什么进展", text: $question).textFieldStyle(.roundedBorder)
                    .onSubmit(ask)
                Button(member.map { "交给\($0.shortName)" } ?? "提问", action: ask).buttonStyle(SoftButton(strong: true))
                    .disabled(question.trimmingCharacters(in: .whitespaces).isEmpty || member == nil)
            }
            Text(note ?? (matched > 0 ? "会附上 \(matched) 篇相关解读\(tag.map { "（只在「\($0)」里找）" } ?? "")，回复在聊天里。" : "问题会连同相关文献的解读一起交给研究成员，回复在聊天里。"))
                .scaledFont(.caption).foregroundStyle(Palette.fine).lineLimit(2)
        }
    }

    private func tags(_ all: [Paper]) -> some View {
        let pending = all.filter { $0.arxiv != nil && $0.arxivVersion == nil }.count
        let counts = ResearchLibrary.tagCounts(all)
        return HStack(spacing:8) {
            Menu {
                Button("全部方向 · \(all.count)") { tag = nil }
                Divider()
                ForEach(counts, id: \.tag) { item in
                    Button("\(item.tag) · \(item.count)") { tag = item.tag }
                }
            } label: {
                Label(tag ?? "全部方向", systemImage:"line.3.horizontal.decrease.circle")
            }.menuStyle(.borderlessButton).fixedSize()
            if tag != nil {
                Button { tag = nil } label: { Image(systemName:"xmark.circle.fill") }.help("清除筛选")
            }
            Spacer()
            if store.paperCatalogBusy { Text("核对原题…").scaledFont(.caption) }
            else if pending > 0 {
                Button("核对原题 \(pending)") { store.updatePaperCatalog(retry:true) }
                    .help("仅将未核对的公开编号发给 arXiv；查不到时保留原题")
            }
        }.buttonStyle(.plain).foregroundStyle(Palette.fine)
    }

    private func openRequested() {
        guard visible, let id = store.requestedPaper else { return }
        store.requestedPaper = nil
        guard let paper = store.papers.first(where:{ $0.id == id }) else { return }
        query = ""; tag = nil; selected = id; note = nil
        collapsed.removeAll()
        if let path = paper.pdf, FileManager.default.fileExists(atPath:path) { return }
        if downloading != id { download(paper) }
    }

    private func row(_ paper: Paper, selected: Bool) -> some View {
        Button { self.selected = paper.id } label: {
            VStack(alignment: .leading, spacing: 3) {
                Text(paper.title).scaledFont(.system(size: 13, weight: .semibold)).lineLimit(3).multilineTextAlignment(.leading)
                Text(meta(paper)).scaledFont(.caption).foregroundStyle(Palette.fine).lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(selected ? Palette.tan.opacity(0.7) : .clear, in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
        }.buttonStyle(.plain).help(paper.title)
    }

    private func meta(_ paper: Paper) -> String {
        [paper.authors.first.map { $0 + (paper.authors.count > 1 ? " 等" : "") }, paper.year.map(String.init),
         paper.pdf != nil ? "PDF" : nil, paper.reading.isEmpty ? nil : "解读"]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private var empty: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(store.researchFilling ? "正在从聊天记录里整理论文…" : "还没有文献").scaledFont(.system(size: 17, weight: .semibold))
            Text("成员回复里的 arXiv、DOI 链接和写进项目的 PDF、解读文件会自动收进来。也可以粘贴链接，或把 PDF 拖到这里。")
                .foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: 440, maxHeight: .infinity).frame(maxWidth: .infinity)
    }

    private func addLink() {
        do { adding = false; note = try store.addPaperLinks(link); link = "" } catch { list = true; note = error.localizedDescription }
    }

    private func addFiles(_ paths: [String]) {
        do { adding = false; note = try store.addPaperFiles(paths) } catch { list = true; note = error.localizedDescription }
    }

    private func choosePDF() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf, UTType(filenameExtension: "md") ?? .plainText]
        panel.allowsMultipleSelection = true
        panel.prompt = "加入文献库"
        if panel.runModal() == .OK { addFiles(panel.urls.map(\.path)) }
    }

    private func ask() {
        do {
            let (member, _) = try store.askLibrary(question, tag: tag)
            asking = false
            note = "已交给\(member.shortName)，回复在聊天里。"
            question = ""
        } catch { list = true; note = error.localizedDescription }
    }

    private func download(_ paper: Paper) {
        downloading = paper.id
        Task {
            defer { if downloading == paper.id { downloading = nil } }
            do {
                _ = try await store.downloadPaper(paper)
                note = nil
            } catch { list = true; note = error.localizedDescription }
        }
    }

}
