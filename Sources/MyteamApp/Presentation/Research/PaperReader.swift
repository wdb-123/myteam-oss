import AppKit
import SwiftUI
import MyteamCore
import MyteamResearch

struct PaperReader: View {
    let store: AppStore
    let paper: Paper
    let file: URL?
    @Binding var list: Bool
    let downloading: UUID?
    let download: () -> Void
    let remove: () -> Void
    @State private var reader = PaperSession()
    @State private var pane: Pane?
    @State private var mark: ReadingMark?
    @State private var prompt = ""
    @State private var study = PaperStudy.guide
    @State private var preparing = false
    @State private var problem: String?
    @State private var detail = false
    @State private var confirmRemoval = false
    @State private var version = "原文"
    @State private var awaiting: String?
    @State private var translationError: String?
    private var translation: PaperTranslations.State { store.paperTranslations.states[paper.id] ?? .init() }
    private var displayed: URL? {
        switch version {
        case "中文": return translation.chinese ?? file
        case "对照": return translation.facing ?? file
        default: return file
        }
    }
    @State private var jump = false
    @State private var target = ""
    @Binding var discussion: [Turn]
    struct Turn: Identifiable {
        let id: UUID
        let name: String
        let question: String
        let page: Int?
    }
    enum Pane { case marks, guide }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { list.toggle() } label: { Image(systemName: "sidebar.left") }
                    .help(list ? "收起文献列表" : "展开文献列表").accessibilityLabel("文献列表")
                Button { detail.toggle() } label: {
                    HStack(spacing: 5) {
                        Text(paper.title).scaledFont(.headline).lineLimit(1).truncationMode(.tail)
                        Image(systemName: "chevron.down").scaledFont(.caption2).foregroundStyle(Palette.fine)
                    }
                }.help("文献信息").popover(isPresented: $detail) { metadata }
                Spacer(minLength: 0)
                if file != nil {
                    controls.fixedSize()
                    Divider().frame(height: 18)
                    translationMenu
                    action(.marks, "批注", "highlighter")
                } else if paper.arxiv != nil && !paper.reading.isEmpty {
                    Button(downloading == paper.id ? "正在下载…" : "下载 PDF", action: download)
                        .buttonStyle(SoftButton(strong: true)).disabled(downloading != nil)
                }
                Menu {
                    ForEach(PaperStudy.reader, id: \.self) { mode in
                        Button(mode.title) { study = mode; pane = .guide; problem = nil }
                    }
                    if pane == .guide {
                        Divider()
                        Button("收起带读") { pane = nil }
                    }
                } label: { Label(pane == .guide ? study.title : "AI 阅读",systemImage:"book") }
                .fixedSize()
                Menu {
                    if let file = displayed { Button("在预览中打开") { NSWorkspace.shared.open(file) } }
                    if let link = paper.link, let url = URL(string:link) { Button("在浏览器查看原文") { NSWorkspace.shared.open(url) } }
                    Button("文献信息") { detail = true }
                    Divider()
                    Button("移出文献库", role: .destructive) { confirmRemoval = true }
                } label: { Image(systemName:"ellipsis.circle") }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("更多操作")
            }
            .buttonStyle(.plain).padding(.horizontal, 16).frame(height: 48)
            Divider()
            if let message = translationError ?? (translation.message.isEmpty ? nil : translation.message) {
                HStack {
                    if translation.running { ProgressView().controlSize(.small) }
                    Text(message).lineLimit(2).textSelection(.enabled)
                    Spacer()
                    if translation.running { Button("停止") { store.paperTranslations.cancel(paper.id) } }
                    else { Button("关闭") { translationError = nil; store.paperTranslations.clearMessage(paper.id) } }
                }.scaledFont(.callout).padding(.horizontal,16).padding(.vertical,6)
            }
            HStack(spacing: 0) {
                if let file = displayed {
                    let notes = store.referenceDatabase.deletingLastPathComponent().appendingPathComponent("PaperNotes/\(paper.id)\(version == "原文" ? "" : "-" + version).json")
                    ReadingPDF(url: file, notes: notes, session: reader).id(file)
                        .frame(maxWidth: 1080)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(Palette.tan.opacity(0.24))
                } else if !paper.reading.isEmpty {
                    ScrollView { ReportCanvas(paper.reading, directory: nil, title: paper.title).padding(24).frame(maxWidth:840) }
                        .frame(maxWidth:.infinity)
                } else {
                    VStack(spacing: 14) {
                        Image(systemName: "doc.richtext").scaledFont(.largeTitle).foregroundStyle(Palette.fine)
                        Text(paper.title).scaledFont(.title3.bold()).textSelection(.enabled)
                        if downloading == paper.id { ProgressView().controlSize(.small) }
                        else if paper.arxiv != nil {
                            Button("下载并阅读", action: download).buttonStyle(SoftButton(strong:true)).disabled(downloading != nil)
                        } else if let link = paper.link, let url = URL(string: link) {
                            Link("打开原文", destination: url)
                        } else { Text("找不到 PDF，请重新添加原件。").foregroundStyle(Palette.fine) }
                    }.padding().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                if let pane {
                    Divider()
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text(pane == .marks ? "我的批注" : "论文带读").scaledFont(.headline)
                            Spacer()
                            Button { self.pane = nil } label: { Image(systemName: "xmark") }.buttonStyle(.plain).help("收起侧栏")
                        }
                        if pane == .marks { notesPanel } else { guide }
                    }.padding(16).frame(width: 320, alignment: .topLeading).frame(maxHeight:.infinity, alignment:.top)
                }
            }
            if let error = reader.error { Text(error).foregroundStyle(.red).padding(8) }
        }
        .task(id:file) { await store.paperTranslations.inspect(paper,host:store) }
        .onChange(of:translation.running) { _,running in
            if !running, let target = awaiting {
                if target == "对照" ? translation.facing != nil : translation.chinese != nil { version = target }
                awaiting = nil
            }
        }
        .alert("从文献库移除这篇论文？", isPresented: $confirmRemoval) {
            Button("取消", role:.cancel) {}
            Button("移出文献库", role:.destructive, action:remove)
        } message: { Text("原始文件将保留。") }
    }

    private var translationMenu: some View {
        Menu {
            Button("原文") { version = "原文"; awaiting = nil }
            if translation.chinese != nil {
                Button("中文译本") { version = "中文"; awaiting = nil }
                Button("左右对照") {
                    if translation.facing != nil { version = "对照" }
                    else { translate(.codex, facing:true) }
                }.disabled(translation.running)
                if version != "原文", let url = displayed {
                    Button("导出" + version + " PDF…") { export(url) }
                }
            } else if !translation.running {
                Text("轻量翻译 · 找不到匹配模型时停止")
                Button("Codex · Mini / Nano") { translate(.codex, light:true) }
                Button("Claude · Cage · Haiku") { translate(.claude, light:true) }
                Button("Cursor · Flash / Haiku / Mini") { translate(.cursor, light:true) }
                Divider()
                Text("默认模型 · 使用所选工具额度")
                ForEach(Engine.allCases, id:\.self) { engine in
                    Button("用 " + engine.displayName + " 翻译全文") { translate(engine) }
                }
            }
        } label: {
            Label(translation.running ? "翻译中" : version == "原文" ? "全文翻译" : version, systemImage:"character.book.closed")
        }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
    }
    private func translate(_ engine:Engine, light:Bool = false, facing:Bool = false) {
        translationError = nil
        do {
            try store.paperTranslations.start(paper,host:store,engine:engine,light:light,first:max(0,reader.page-1),facing:facing)
            awaiting = facing ? "对照" : "中文"
        } catch { translationError = error.localizedDescription }
    }
    private func export(_ url:URL) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = (file?.deletingPathExtension().lastPathComponent ?? "论文") + "-" + version + ".pdf"
        guard panel.runModal() == .OK, let target = panel.url else { return }
        guard target.resolvingSymlinksInPath() != file?.resolvingSymlinksInPath() else {
            translationError = "请选择其他文件名，保留原始论文。";return
        }
        do { try Data(contentsOf:url).write(to:target,options:.atomic) }
        catch { translationError = error.localizedDescription }
    }

    private var metadata: some View {
        VStack(alignment:.leading, spacing:8) {
            Text(paper.title).scaledFont(.headline).fixedSize(horizontal:false, vertical:true)
            if let topic = paper.topic { Text("研究方向 · " + topic) }
            if let version = paper.arxivVersion {
                Text("arXiv " + version + " · " + (paper.subjects ?? []).joined(separator:", ")).foregroundStyle(Palette.fine)
            }
            if let alias = paper.previousTitle { Text("原库名 · " + alias).foregroundStyle(Palette.fine) }
            if !paper.authors.isEmpty { ScrollView { Text(paper.authors.joined(separator:", ")) }.frame(maxHeight:120) }
            if let task = paper.task { Text(task) }
            Text([paper.employee, paper.arxiv, paper.added.formatted(date:.abbreviated,time:.omitted)].compactMap { $0 }.joined(separator:" · ")).foregroundStyle(Palette.fine)
        }.textSelection(.enabled).padding(16).frame(width:360, alignment:.leading)
    }
    private func action(_ option: Pane, _ title: String, _ icon: String) -> some View {
        Button { pane = pane == option ? nil : option } label: {
            HStack(spacing: 5) { Image(systemName: icon); Text(title) }
                .padding(.horizontal, 9).frame(height: 28)
                .background(pane == option ? Palette.tan : .clear, in: RoundedRectangle(cornerRadius:7))
        }.fixedSize()
    }
    private var controls: some View {
        HStack(spacing: 12) {
            Button { reader.go(reader.page - 1) } label: { Image(systemName: "chevron.left") }.disabled(reader.page <= 1).help("上一页")
            Button("\(reader.page) / \(reader.count)") { target = "\(reader.page)"; jump = true }
                .monospacedDigit().help("跳到指定页").popover(isPresented: $jump) {
                    HStack {
                        TextField("页码", text: $target).frame(width:70).onSubmit(go)
                        Button("前往", action: go)
                    }.padding()
                }
            Button { reader.go(reader.page + 1) } label: { Image(systemName: "chevron.right") }.disabled(reader.page >= reader.count).help("下一页")
            Divider().frame(height:18)
            Button { reader.zoom(-1) } label: { Image(systemName:"minus.magnifyingglass") }.help("缩小")
            Button { reader.zoom(0) } label: { Image(systemName:"arrow.left.and.right.square") }.help("适应窗口")
            Button { reader.zoom(1) } label: { Image(systemName:"plus.magnifyingglass") }.help("放大")
        }
    }
    private func go() {
        if let number = Int(target), number > 0, number <= reader.count { reader.go(number); jump = false }
    }
    private var notesPanel: some View {
        VStack(alignment:.leading, spacing: 10) {
            if let draft = mark {
                Text("第 \(draft.page) 页").scaledFont(.caption).foregroundStyle(Palette.fine)
                if !draft.quote.isEmpty { Text(draft.quote).lineLimit(4).padding(7).background(Color.yellow.opacity(0.20)) }
                TextField("写下想法…", text: Binding(get:{ mark?.text ?? "" },set:{ mark?.text = $0 }),axis:.vertical)
                    .lineLimit(3...7).textFieldStyle(.roundedBorder)
                HStack {
                    Button("取消") { mark = nil }.buttonStyle(SoftButton())
                    Spacer()
                    Button("保存批注") { if reader.save(draft) { mark = nil } }.buttonStyle(SoftButton(strong:true))
                        .disabled(draft.quote.isEmpty && draft.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
                }
            } else {
                Button(reader.selection.isEmpty ? "给第 \(reader.page) 页写批注" : "高亮并批注选文") { mark = reader.capture() }
                    .buttonStyle(SoftButton(strong:true)).disabled(reader.count == 0)
            }
            Divider()
            if reader.marks.isEmpty {
                Text("在正文中选中文字可高亮。批注保存在本机，原 PDF 保持不变。").scaledFont(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal:false, vertical:true)
            }
            ScrollView {
                LazyVStack(alignment:.leading, spacing:12) {
                    ForEach(reader.marks) { item in
                        HStack {
                            Button("第 \(item.page) 页") { reader.go(item.page) }.buttonStyle(.link)
                            Spacer()
                            Menu {
                                Button("编辑") { mark = item }.disabled(mark != nil)
                                Button("删除批注", role:.destructive) { _ = reader.save(item, remove:true) }.disabled(mark?.id == item.id)
                            } label: { Image(systemName:"ellipsis") }.menuStyle(.borderlessButton).fixedSize()
                        }
                        if !item.quote.isEmpty { Text(item.quote).lineLimit(5).padding(6).background(Color.yellow.opacity(0.2)) }
                        if !item.text.isEmpty { Text(item.text) }
                        Divider()
                    }
                }.textSelection(.enabled)
            }
        }
    }

    private var guide: some View {
        VStack(alignment:.leading, spacing:10) {
            Picker("阅读方式",selection:$study) {
                ForEach(PaperStudy.reader,id:\.self) { Text($0.title).tag($0) }
            }.labelsHidden().pickerStyle(.segmented).disabled(preparing)
            .onChange(of:study) { _,_ in problem = nil }
            ScrollView {
                VStack(alignment:.leading, spacing:12) {
                    if study == .guide && paper.reading.isEmpty && discussion.isEmpty {
                        Text("选中一段文字，或直接问当前页。").foregroundStyle(Palette.fine)
                        ForEach(["用通俗的话解释这段", "这项方法解决了什么问题？", "实验结论有哪些局限？"], id:\.self) { q in
                            Button(q) { prompt = q }.buttonStyle(.link)
                        }
                    }
                    ForEach(discussion.reversed()) { turn in
                        Divider()
                        Text(turn.question).fontWeight(.medium)
                        Text(turn.name + (turn.page.map { " · 第 \($0) 页" } ?? "")).scaledFont(.caption).foregroundStyle(Palette.fine)
                        if let reply = store.remoteReply(to:turn.id) { ReportCanvas(reply,directory:nil,title:paper.title) }
                        else { Text("已交给研究成员，可在聊天查看进度。").foregroundStyle(Palette.fine) }
                    }
                    if !paper.reading.isEmpty { ReportCanvas(paper.reading, directory:nil, title:paper.title) }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
            if let problem { Text(problem).foregroundStyle(.red).scaledFont(.caption) }
            if study == .guide {
                Text(file == nil ? "依据现有解读" : reader.selection.isEmpty ? "引用原文第 \(reader.page) 页" : "选文 · \(reader.selection.prefix(100))")
                    .scaledFont(.caption).foregroundStyle(Palette.fine).lineLimit(3)
            } else {
                Text(study == .triage ? "原文速读 · 贡献、证据与精读建议" : "从实验结果倒推复现步骤，仅生成方案")
                    .scaledFont(.caption).foregroundStyle(Palette.fine)
            }
            TextField(study.question,text:$prompt,axis:.vertical).lineLimit(2...5).textFieldStyle(.roundedBorder)
            HStack {
                Spacer()
                if file == nil && study != .guide {
                    Button(downloading == paper.id ? "正在下载…" : "下载原文",action:download)
                        .disabled(downloading != nil || paper.arxiv == nil)
                } else {
                    Button(preparing ? "准备原文…" : "请\(store.researchMember?.shortName ?? "研究成员")\(study.title)") {
                        sendStudy()
                    }.buttonStyle(SoftButton(strong:true)).disabled(preparing || store.researchMember == nil)
                }
            }
        }
    }

    private func sendStudy() {
        let mode = study
        let page = mode == .guide && file != nil ? reader.capture().page : nil
        let selection = reader.selection
        let draft = prompt
        let question = draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty ? mode.question : draft
        let label = "【\(mode.title)】" + question
        preparing = true
        Task { @MainActor in
            defer { preparing = false }
            do {
                let material = try await mode.material(for:paper,page:page,selection:selection)
                let (member,id) = try store.askLibrary("《\(paper.title)》" + label,tag:nil,paper:paper,studyContext:material)
                discussion.append(Turn(id:id,name:member.shortName,question:label,page:page))
                if prompt == draft { prompt = "" }
                problem = nil
            } catch { problem = error.localizedDescription }
        }
    }
}
