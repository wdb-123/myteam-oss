import SwiftUI
import PDFKit
import Translation

// MARK: Offline translation

/// Apple's on-device translation, English to Simplified Chinese. A session only lives inside a view's
/// translationTask, so the open reader hosts one and paragraphs are fed to it one at a time.
/// Without the language pack, the first request lets iOS offer the download.
@MainActor @Observable final class PhoneTranslator {
    static let shared = PhoneTranslator()
    enum State { case unknown, installed, supported, unsupported }
    private(set) var state: State = .unknown
    private struct Job { let id: UUID; let text: String?; let reply: CheckedContinuation<String, Error> }
    @ObservationIgnored private var inbox: AsyncStream<Job>.Continuation?
    @ObservationIgnored private var waiting: [UUID: CheckedContinuation<String, Error>] = [:]
    @ObservationIgnored private var host = 0

    static let source = Locale.Language(identifier: "en")
    static let target = Locale.Language(identifier: "zh-Hans")

    var available: Bool { if #available(iOS 18.0, *) { return state != .unsupported } else { return false } }

    func refresh() async {
        guard #available(iOS 18.0, *) else { state = .unsupported; return }
        switch await LanguageAvailability().status(from: Self.source, to: Self.target) {
        case .installed: state = .installed
        case .supported: state = .supported
        default: state = .unsupported
        }
    }

    func translate(_ text: String) async throws -> String { try await submit(text) }
    /// Ask iOS to download the language pack now; it shows its own sheet.
    func prepare() async throws { _ = try await submit(nil) }

    private func submit(_ text: String?) async throws -> String {
        guard let inbox else { throw ClientError("iPhone 离线翻译未就绪") }
        let id = UUID()
        return try await withCheckedThrowingContinuation { reply in
            waiting[id] = reply
            inbox.yield(Job(id: id, text: text, reply: reply))
        }
    }

    @available(iOS 18.0, *)
    func serve(_ session: TranslationSession) async {
        let (stream, sink) = AsyncStream<Job>.makeStream()
        inbox?.finish()
        inbox = sink
        host += 1
        let mine = host
        await refresh()
        for await job in stream {
            guard waiting.removeValue(forKey: job.id) != nil else { continue }
            do {
                if let text = job.text {
                    let reply = try await session.translate(text)
                    job.reply.resume(returning: reply.targetText)
                } else {
                    try await session.prepareTranslation()
                    job.reply.resume(returning: "")
                }
            } catch { job.reply.resume(throwing: ClientError("iPhone 离线翻译不可用：" + error.localizedDescription)) }
            if state != .installed { await refresh() }
        }
        // The reader closed: fail what is still queued, never leave a caller waiting.
        guard host == mine else { return }
        inbox = nil
        for reply in waiting.values { reply.resume(throwing: ClientError("阅读器已关闭")) }
        waiting = [:]
    }
}

struct OfflineTranslationHost: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 18.0, *) {
            content.translationTask(source: PhoneTranslator.source, target: PhoneTranslator.target) { session in
                await PhoneTranslator.shared.serve(session)
            }
        } else { content }
    }
}

// MARK: Page layout

/// Paragraphs, captions and figure areas of one PDF page, in page coordinates (origin bottom left).
struct PaperBlock: Equatable {
    var rect: CGRect
    var lines: [CGRect]
    var text: String
    var caption: Caption?
    enum Caption: Equatable { case figure, table }
}

struct PaperPick: Equatable {
    let page: Int
    let rect: CGRect
    let lines: [CGRect]
    let text: String
    let figure: Bool
}

@MainActor enum PaperLayout {
    private static var cache: [ObjectIdentifier: [Int: [PaperBlock]]] = [:]

    static func forget(_ document: PDFDocument) { cache[ObjectIdentifier(document)] = nil }

    /// Lines grouped into paragraphs. Each page is read once and kept while the paper is open.
    static func blocks(_ document: PDFDocument, _ index: Int) -> [PaperBlock] {
        if let known = cache[ObjectIdentifier(document)]?[index] { return known }
        guard let page = document.page(at: index) else { return [] }
        var lines: [(rect: CGRect, text: String)] = []
        for line in page.selection(for: page.bounds(for: .cropBox))?.selectionsByLine() ?? [] {
            let text = (line.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let rect = line.bounds(for: page)
            if !text.isEmpty, rect.width > 1, rect.height > 1 { lines.append((rect, text)) }
        }
        var blocks: [PaperBlock] = []
        for line in lines {
            let caption = captionKind(line.text)
            if caption == nil, var last = blocks.last, last.caption == nil || last.lines.count < 6,
               let prev = last.lines.last, continues(prev, line.rect) {
                last.rect = last.rect.union(line.rect)
                last.lines.append(line.rect)
                last.text = join(last.text, line.text)
                blocks[blocks.count - 1] = last
            } else {
                blocks.append(PaperBlock(rect: line.rect, lines: [line.rect], text: line.text, caption: caption))
            }
        }
        cache[ObjectIdentifier(document), default: [:]][index] = blocks
        return blocks
    }

    private static func continues(_ prev: CGRect, _ next: CGRect) -> Bool {
        let height = max(prev.height, 1)
        let gap = prev.minY - next.maxY
        let overlap = min(prev.maxX, next.maxX) - max(prev.minX, next.minX)
        // A line that stops short ends its paragraph; one that starts far right is a heading or an attribution.
        let endsShort = prev.maxX < next.maxX - max(15, height * 1.5)
        let offset = prev.minX > next.minX + next.width * 0.25
        return gap > -height * 0.5 && gap < height * 0.9 && overlap > min(prev.width, next.width) * 0.3
            && abs(next.height - prev.height) < height * 0.45 && !endsShort && !offset
    }

    private static func join(_ a: String, _ b: String) -> String {
        if a.hasSuffix("-"), let first = b.first, first.isLowercase { return String(a.dropLast()) + b }
        let cjk = a.last.map { $0.unicodeScalars.first!.value > 0x2e80 } ?? false
        return a + (cjk ? "" : " ") + b
    }

    private static func captionKind(_ text: String) -> PaperBlock.Caption? {
        let head = text.prefix(12).lowercased()
        let starts = { (word: String) -> Bool in
            guard head.hasPrefix(word) else { return false }
            let rest = head.dropFirst(word.count).drop { $0 == " " || $0 == "." }
            return rest.first?.isNumber == true || rest.first == "s"
        }
        if starts("figure") || starts("fig") || starts("图") { return .figure }
        if starts("table") || starts("表") { return .table }
        return nil
    }

    /// A text block that reads as running prose, which no figure crosses.
    /// Table rows and figure labels are wide but sparse; prose packs about a character every 6 points.
    private static func prose(_ b: PaperBlock, page: CGRect) -> Bool {
        guard b.caption == nil, b.rect.width > page.width * 0.3, b.lines.count >= 2 || b.text.count > 160 else { return false }
        let perLine = Double(b.text.count) / Double(b.lines.count)
        return perLine >= Double(b.rect.width) / 7
    }

    /// A figure sits above its caption and a table below; either reaches to the nearest prose.
    static func area(of caption: PaperBlock, in blocks: [PaperBlock], page: CGRect) -> CGRect? {
        let span = (caption.rect.minX - 12)...(caption.rect.maxX + 12)
        let across = blocks.filter { prose($0, page: page) && $0.rect.maxX > span.lowerBound && $0.rect.minX < span.upperBound }
        let r: CGRect
        if caption.caption == .figure {
            let top = across.filter { $0.rect.minY > caption.rect.maxY + 2 }.map(\.rect.minY).min() ?? page.maxY - 36
            r = CGRect(x: span.lowerBound, y: caption.rect.minY, width: span.upperBound - span.lowerBound, height: top - caption.rect.minY)
        } else {
            let bottom = across.filter { $0.rect.maxY < caption.rect.minY - 2 }.map(\.rect.maxY).max() ?? page.minY + 36
            r = CGRect(x: span.lowerBound, y: bottom, width: span.upperBound - span.lowerBound, height: caption.rect.maxY - bottom)
        }
        return r.height > caption.rect.height * 2.5 ? r.intersection(page) : nil
    }

    /// A figure or table by its area first, then the paragraph under the finger.
    static func pick(_ document: PDFDocument, page index: Int, at point: CGPoint) -> PaperPick? {
        guard let page = document.page(at: index) else { return nil }
        let blocks = blocks(document, index)
        let bounds = page.bounds(for: .cropBox)
        for caption in blocks where caption.caption != nil {
            if let area = area(of: caption, in: blocks, page: bounds), area.insetBy(dx: -6, dy: -6).contains(point) {
                return PaperPick(page: index, rect: area, lines: [], text: caption.text, figure: true)
            }
        }
        guard let hit = blocks.first(where: { $0.rect.insetBy(dx: -5, dy: -4).contains(point) }) else { return nil }
        return PaperPick(page: index, rect: hit.rect, lines: hit.lines, text: hit.text, figure: false)
    }

    /// The area as a JPEG for the researcher, at most about 1500 × 2000 pixels.
    static func picture(_ document: PDFDocument, page index: Int, area: CGRect) -> UIImage? {
        guard let page = document.page(at: index) else { return nil }
        let box = page.bounds(for: .cropBox)
        let crop = area.intersection(box)
        guard crop.width > 4, crop.height > 4 else { return nil }
        let scale = min(8, min(1500 / crop.width, 2000 / crop.height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: crop.width * scale, height: crop.height * scale), format: format).image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: crop.width * scale, height: crop.height * scale))
            let cg = ctx.cgContext
            cg.translateBy(x: 0, y: crop.height * scale)
            cg.scaleBy(x: scale, y: -scale)
            cg.translateBy(x: box.minX - crop.minX, y: box.minY - crop.minY)
            page.draw(with: .cropBox, to: cg)
        }
    }
}

// MARK: Entry

/// What a paper opens to: its Chinese 解读 when there is one, else the PDF on this phone,
/// else a download that opens the reader when it finishes.
struct PaperSheet: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: PhoneModel.Preview
    @State private var pdf: SavedPaper?
    @State private var reading = false
    @State private var paged = false
    @State private var decided = false

    var body: some View {
        Group {
            if paged { PhonePaperReader(target: target) }
            else if let pdf { PaperReaderView(paper: pdf, readingAvailable: reading || model.hasReading(pdf.id), close: { if reading { self.pdf = nil } else { dismiss() } }, showReading: { self.pdf = nil; reading = true }) }
            else if reading { ReadingView(row: row, close: { dismiss() }, original: openOriginal) }
            else { fetching }
        }
        .background(Color.paper.ignoresSafeArea()).foregroundStyle(Color.ink)
        .onAppear {
            guard !decided else { return }
            decided = true
            let ev = PhoneModel.paperEv(target.id)
            if model.hasReading(target.id) || model.study(for: ev) != nil { reading = true }
            else if let saved = model.saved(target.id) { pdf = saved }
            else { model.download(row) }
        }
        .onChange(of: model.saved(target.id)?.saved) { _, now in
            if now != nil, !reading, pdf == nil, let saved = model.saved(target.id) { pdf = saved }
        }
    }

    private var row: RemotePacket.Item {
        model.catalogRow(target.id) ?? model.catalogRow(PhoneModel.paperEv(target.id))
            ?? RemotePacket.Item(id: target.id, r: "阅读 PDF", x: target.title)
    }

    private func openOriginal() {
        let original = PhoneModel.paperEv(target.id)
        if let saved = model.saved(original) { pdf = saved; return }
        model.download(model.catalogRow(original) ?? row)
        reading = false
    }

    private var fetching: some View {
        VStack(spacing: 0) {
            HStack {
                Text(PhoneModel.plainTitle(target.title)).font(.subheadline.weight(.semibold)).lineLimit(2)
                Spacer()
                // The download keeps going; the library row shows its ring.
                Button("完成") { dismiss() }.frame(minHeight: 44)
            }.padding(.horizontal).padding(.vertical, 6)
            Divider()
            Spacer()
            VStack(spacing: 14) {
                if let job = model.downloading(row.id) {
                    if job.fraction > 0 { ProgressView(value: job.fraction) } else { ProgressView() }
                    Text(job.fraction > 0 ? "正在下载 PDF · \(Int(job.fraction * 100))%" + (job.remaining().map { " · 还需" + $0 } ?? "")
                         : job.started ? "Mac 正在准备原件…" : "排队中…")
                    Text("下载完成后自动打开，之后离线也能读").font(.footnote).foregroundStyle(Color.fine)
                } else if let error = model.downloadErrors[row.id] {
                    Text(error).multilineTextAlignment(.center)
                    if error.contains(" MB") {
                        Button("在线逐页阅读") { paged = true }.buttonStyle(.borderedProminent).tint(Color.ink)
                    } else {
                        Button("重试") { model.download(row) }.buttonStyle(.borderedProminent).tint(Color.ink)
                    }
                } else if !model.online {
                    Text("连接 Mac 后可下载这篇论文").foregroundStyle(Color.fine)
                }
            }.padding(30)
            Spacer()
        }
    }
}

// MARK: 解读

struct ReadingView: View {
    @Environment(PhoneModel.self) private var model
    let row: RemotePacket.Item
    let close: () -> Void
    let original: () -> Void
    @State private var text: String?
    @State private var failure = ""
    @State private var retry = 0
    @State private var confirm = false
    @State private var showDraft = false

    private var ev: String { PhoneModel.paperEv(row.id) }

    var body: some View {
        let job = model.study(for: ev)?.study
        VStack(spacing: 0) {
            HStack(alignment: .top) {
                Button("返回", systemImage: "chevron.left", action: close).labelStyle(.iconOnly).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 3) {
                    Text(PhoneModel.plainTitle(row.x)).font(.headline).lineLimit(2)
                    Text([row.paperAuthor, row.who == "Mac 文献库" ? nil : row.who, row.paperTopic].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Color.fine).lineLimit(1)
                }
                Spacer()
                Button(originalLabel, action: original).font(.subheadline.weight(.semibold)).frame(minHeight: 44)
            }.padding(.horizontal, 8).padding(.top, 8)
            Divider()
            if let job { status(job) }
            else if let error = model.studyErrors[ev] {
                HStack {
                    Text(error).font(.footnote)
                    Spacer()
                    Button("再试一次") { model.startReading(row, again: model.readingSizes[ev] != nil) }.font(.footnote.bold())
                }.padding(.horizontal).padding(.vertical, 8).background(Color.tan.opacity(0.3))
            }
            content(job)
            if job == nil, model.readingSizes[ev] != nil, model.online {
                Divider()
                Button("重新解读") { confirm = true }.frame(maxWidth: .infinity, minHeight: 46)
            }
        }
        .confirmationDialog("请\(model.researcherName)重新解读？", isPresented: $confirm, titleVisibility: .visible) {
            Button("重新解读") { model.startReading(row, again: true) }
        } message: { Text("通读原文重写一份，写好后替换当前解读。使用其 AI 额度，通常需要几分钟。") }
        .task(id: "\(retry)-\(model.readingVersion)-\(model.online)") {
            if let cached = model.cachedReading(ev) { text = cached }
            guard model.online, model.readingSizes[ev] != nil else { return }
            if model.readingVersion == 0, text != nil, model.savedReadings.contains(ev),
               text?.count == model.readingSizes[ev] { return }
            failure = ""
            do { text = try await model.fetchReading(ev) }
            catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }

    private var originalLabel: String {
        if model.saved(ev) != nil { return "看原文" }
        if let job = model.downloading(ev) { return job.fraction > 0 ? "下载中 \(Int(job.fraction * 100))%" : "下载中…" }
        return "看原文"
    }

    private func status(_ job: PhoneStudy) -> some View {
        let chars = job.draft.count
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(job.person + (job.again ? " 正在重新解读" : " 正在解读")
                     + (chars > 0 ? " · 已写 \(chars) 字" : job.accepted ? " · 正在读原文" : " · 正在发送")).font(.footnote.weight(.semibold))
                Spacer()
                if chars > 0, text != nil {
                    Button(showDraft ? "看当前解读" : "看实时稿") { showDraft.toggle() }.font(.footnote)
                }
            }
            if chars == 0, !job.step.isEmpty { Text(job.step.prefix(80)).font(.caption).foregroundStyle(Color.fine).lineLimit(1) }
            Text("使用\(job.person)在 Mac 上的 AI 额度").font(.caption2).foregroundStyle(Color.fine)
        }.padding(.horizontal).padding(.vertical, 8).background(Color.tan.opacity(0.3))
    }

    @ViewBuilder private func content(_ job: PhoneStudy?) -> some View {
        if let job, !job.draft.isEmpty, text == nil || showDraft {
            markdown(job.draft, id: "draft-" + ev)
        } else if let text {
            markdown(text, id: "reading-" + ev)
        } else {
            Spacer()
            VStack(spacing: 14) {
                if job != nil {
                    Text("写好前可以先看原文，或退出去读别的，完成后这里会自动更新。").foregroundStyle(Color.fine)
                } else if !failure.isEmpty {
                    Text(failure)
                    Button("重试") { retry += 1 }
                } else if model.readingSizes[ev] == nil {
                    Text("这篇论文还没有中文解读").foregroundStyle(Color.fine)
                    Button("AI 解读") { model.startReading(row) }.buttonStyle(.borderedProminent).tint(Color.ink)
                        .disabled(!model.online)
                    Text("由\(model.researcherName)通读原文写成，使用其 AI 额度").font(.footnote).foregroundStyle(Color.fine)
                } else if model.online { ProgressView("正在从 Mac 读取解读…") }
                else { Text("连接 Mac 后可查看这篇解读").foregroundStyle(Color.fine) }
            }.multilineTextAlignment(.center).padding(30)
            Spacer()
        }
    }

    private func markdown(_ text: String, id: String) -> some View {
        Transcript(model: model, report: .init(id: id, r: "report", x: text))
    }
}

// MARK: PDF reader

struct PaperReaderView: View {
    @Environment(PhoneModel.self) private var model
    let paper: SavedPaper
    let readingAvailable: Bool
    let close: () -> Void
    let showReading: () -> Void
    @State private var document: PDFDocument?
    @State private var shown: SavedPaper?
    @State private var page = 0
    @State private var jump: (page: Int, token: Int)?
    @State private var pick: PaperPick?
    @State private var translated = ""
    @State private var translating = false
    @State private var translateNote = ""
    @State private var asking: PaperPick?
    @State private var askingPage: Int?
    @State private var answer: String?
    @State private var listing = false
    @State private var textMode = false
    @State private var jumping = false
    @State private var jumpText = ""
    @State private var notice = ""

    private var current: SavedPaper { shown ?? paper }
    private var positionKey: String { "myteam.paper.page." + PaperShelf.key(current.id) }

    var body: some View {
        VStack(spacing: 0) {
            top
            Divider()
            ZStack(alignment: .bottom) {
                if let document {
                    if textMode {
                        PaperTextView(document: document, start: page, page: $page)
                    } else {
                        PaperPDFView(document: document, start: UserDefaults.standard.integer(forKey: positionKey),
                                     page: $page, jump: jump, pick: pick) { index, point in
                            tap(document, index, point)
                        }.id(current.id)
                    }
                    if let pick { card(pick) }
                } else {
                    VStack { Spacer(); Text(notice.isEmpty ? "正在打开…" : notice).foregroundStyle(Color.fine); Spacer() }
                }
            }
            if !notice.isEmpty && document != nil {
                Text(notice).font(.footnote).foregroundStyle(Color.fine).padding(.vertical, 6)
            }
        }
        .modifier(OfflineTranslationHost())
        .onAppear { model.offlineTranslate = { try await PhoneTranslator.shared.translate($0) } }
        .onDisappear { model.offlineTranslate = nil }
        .task(id: current.id) {
            open()
            #if DEBUG
            await checkTap()
            #endif
        }
        .onChange(of: page) { _, now in UserDefaults.standard.set(now, forKey: positionKey) }
        .onDisappear { if let document { PaperLayout.forget(document) } }
        .sheet(item: Binding(get: { answer.map { AnswerID(id: $0) } }, set: { answer = $0?.id })) { item in
            AnswerSheet(paper: paper, id: item.id, document: document)
        }
        .sheet(item: Binding(get: { asking.map { AskTarget(pick: $0) } ?? askingPage.map { AskTarget(page: $0) } },
                             set: { if $0 == nil { asking = nil; askingPage = nil } })) { target in
            AskSheet(target: target) { question, instruction in
                send(target, question: question, instruction: instruction)
            }.presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $listing) {
            AskList(paper: paper) { id in listing = false; answer = id }
        }
        .alert("跳到第几页", isPresented: $jumping) {
            TextField("1 – \(document?.pageCount ?? 1)", text: $jumpText).keyboardType(.numberPad)
            Button("跳转") {
                if let n = Int(jumpText), (1...(document?.pageCount ?? 1)).contains(n) {
                    textMode = false
                    jump = (n - 1, (jump?.token ?? 0) + 1)
                }
                jumpText = ""
            }
            Button("取消", role: .cancel) { jumpText = "" }
        }
    }

    private var top: some View {
        HStack(spacing: 4) {
            Button("返回", systemImage: "chevron.left", action: close).labelStyle(.iconOnly).frame(width: 44, height: 44)
            VStack(alignment: .leading, spacing: 1) {
                Text(PhoneModel.plainTitle(current.title)).font(.subheadline.weight(.semibold)).lineLimit(1)
                Text([document.map { "\(page + 1) / \($0.pageCount)" }, current.chinese ? "中文译本" : nil,
                      textMode ? "文字版" : nil].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).monospacedDigit().foregroundStyle(Color.fine)
            }
            Spacer()
            Button(readingAvailable || model.study(for: paper.ev) != nil ? "解读" : "AI 解读") {
                if !(readingAvailable || model.study(for: paper.ev) != nil) {
                    model.startReading(model.catalogRow(paper.ev) ?? RemotePacket.Item(id: paper.ev, r: "阅读 PDF", x: paper.title))
                }
                if let error = model.studyErrors[paper.ev], model.study(for: paper.ev) == nil { notice = error; return }
                showReading()
            }.font(.subheadline.weight(.semibold)).padding(.horizontal, 6).frame(minHeight: 44)
            translateMenu
            Menu {
                Button("问 AI · 这一页", systemImage: "questionmark.bubble") { askingPage = page }
                let count = model.asks(for: paper.ev).count
                Button("我的提问\(count > 0 ? "（\(count)）" : "")", systemImage: "list.bullet") { listing = true }
                Button("跳页", systemImage: "arrow.down.to.line") { jumping = true }
                ShareLink(item: PaperShelf.url(current.file), preview: SharePreview(PhoneModel.plainTitle(current.title))) {
                    Label("另存或分享 PDF", systemImage: "square.and.arrow.up")
                }
            } label: { Image(systemName: "ellipsis.circle").frame(width: 40, height: 44) }
        }.padding(.horizontal, 6)
    }

    /// One control names the other version, like Android: the Chinese text or the original.
    private var translateMenu: some View {
        let zh = model.saved(PhoneModel.chineseID(paper.id))
        return Menu {
            if current.chinese {
                Button("看原文 PDF") { switchTo(paper) }
            } else if let zh {
                Button("看中文译本 PDF") { switchTo(zh) }
            }
            Button(textMode ? "回到 PDF" : "文字版 · 逐段中文", systemImage: "text.alignleft") { pick = nil; textMode.toggle() }
            switch PhoneTranslator.shared.state {
            case .installed: Text("iPhone 离线翻译已就绪，不连 Mac 也能看中文")
            case .supported: Button("下载 iPhone 离线翻译（英语 → 中文）", systemImage: "arrow.down.circle") { downloadPack() }
            case .unsupported: Text(PhoneTranslator.shared.available ? "这台 iPhone 不支持英译中离线翻译" : "离线翻译需要 iOS 18 或更新版本")
            case .unknown: EmptyView()
            }
            if !current.chinese, model.online, zh == nil {
                Section(model.translationNotes[paper.ev].map { "Mac 全文翻译 · " + $0 } ?? "Mac 全文翻译（使用 AI 额度）") {
                    Button("查询 Mac 译本或进度") { translation(nil) }
                    ForEach(["Codex", "Claude Code", "Cursor"], id: \.self) { tool in
                        Button("用 \(tool) 翻译全文") { translation(tool) }
                    }
                }
            }
        } label: {
            Text(current.chinese ? "看原文" : zh != nil ? "看中文" : "中文").font(.subheadline.weight(.semibold))
                .padding(.horizontal, 9).padding(.vertical, 5).background(Color.tan.opacity(0.45), in: RoundedRectangle(cornerRadius: 9))
        }
    }

    private func downloadPack() {
        notice = "请在弹出的窗口中下载语言包"
        Task {
            do { try await PhoneTranslator.shared.prepare(); notice = PhoneTranslator.shared.state == .installed ? "离线翻译已就绪" : "" }
            catch { notice = error.localizedDescription }
        }
    }

    private func switchTo(_ other: SavedPaper) {
        pick = nil
        let at = page
        shown = other.id == paper.id ? nil : other
        UserDefaults.standard.set(at, forKey: "myteam.paper.page." + PaperShelf.key(other.id))
    }

    private func translation(_ engine: String?) {
        let ev = paper.ev
        notice = engine == nil ? "正在查询 Mac…" : "已请求 Mac 翻译，可离开阅读界面"
        Task {
            do {
                let state = try await model.paperTranslation(ev, engine: engine, page: page)
                notice = state.text.isEmpty ? (state.state == "ready" ? "正在下载中文译本" : "正在翻译") : state.text
                if state.state == "running" || state.state == "ready" { model.followTranslation(paper) }
            } catch { notice = error.localizedDescription }
        }
    }

    private func open() {
        pick = nil
        let url = PaperShelf.url(current.file)
        guard let pdf = PDFDocument(url: url), pdf.pageCount > 0 else {
            document = nil
            notice = "本地文件无法打开，请在资料中重新下载"
            return
        }
        document = pdf
        page = min(UserDefaults.standard.integer(forKey: positionKey), pdf.pageCount - 1)
    }

    #if DEBUG
    /// Xcode-only: MYTEAM_CHECK_TAP="page,x,y" (fractions from the top left) taps there; MYTEAM_CHECK_TEXT opens the text view.
    private func checkTap() async {
        let env = ProcessInfo.processInfo.environment
        if env["MYTEAM_CHECK_TEXT"] == "1" { textMode = true }
        guard let spec = env["MYTEAM_CHECK_TAP"]?.split(separator: ",").compactMap({ Double($0) }), spec.count == 3,
              let document, let target = document.page(at: Int(spec[0])) else { return }
        try? await Task.sleep(for: .seconds(0.8))
        jump = (Int(spec[0]), 1)
        try? await Task.sleep(for: .seconds(1))
        let box = target.bounds(for: .cropBox)
        tap(document, Int(spec[0]), CGPoint(x: box.minX + box.width * spec[1], y: box.maxY - box.height * spec[2]))
        if env["MYTEAM_CHECK_ASK"] == "1", let pick { asking = pick; self.pick = nil }
    }
    #endif

    private func tap(_ document: PDFDocument, _ index: Int, _ point: CGPoint) {
        if pick != nil { pick = nil; return }
        guard let found = PaperLayout.pick(document, page: index, at: point) else { return }
        pick = found
        translated = ""
        translateNote = ""
        let text = found.text
        if found.text.count < 2 || found.text.allSatisfy({ !$0.isLetter }) {
            translated = text; translateNote = "符号或编号，保留原文"; return
        }
        translating = true
        Task {
            do {
                let result = try await model.translation(text)
                if pick?.text == text { translated = result.text; translateNote = result.source }
            } catch {
                if pick?.text == text { translated = text; translateNote = error.localizedDescription }
            }
            if pick?.text == text { translating = false }
        }
    }

    private func latest(_ pick: PaperPick) -> PaperAsk? {
        model.asks(for: paper.ev).last { $0.page == pick.page && $0.quote == pick.text }
    }

    private func card(_ pick: PaperPick) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            let shown = translating && translated.isEmpty ? "正在翻译…" : translated
            let words = Text(shown).font(.system(size: 16)).lineSpacing(3)
                .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            if shown.count > 180 { ScrollView { words }.frame(height: 200) } else { words }
            HStack(spacing: 14) {
                if translating { ProgressView().controlSize(.small) }
                Text((pick.figure ? "图注 · " : "") + translateNote).font(.caption).foregroundStyle(Color.fine).lineLimit(1)
                Spacer()
                if let asked = latest(pick) {
                    Button("看回答") { self.pick = nil; answer = asked.id }.font(.subheadline.bold())
                }
                Button("复制") { UIPasteboard.general.string = translated.isEmpty ? pick.text : translated }.font(.subheadline)
                Button("问 AI") { asking = pick; self.pick = nil }.font(.subheadline.bold())
                Button("关闭", systemImage: "xmark") { self.pick = nil }.labelStyle(.iconOnly).foregroundStyle(Color.fine)
            }.frame(minHeight: 36)
        }
        .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 4)
        .background(Color.page, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Color.tan, lineWidth: 1))
        .shadow(color: .black.opacity(0.12), radius: 10, y: 3)
        .padding(10)
        .foregroundStyle(Color.ink).tint(Color.blueInk)
    }

    private func send(_ target: AskTarget, question: String, instruction: String) {
        guard let document else { return }
        var picture: Data?
        var box: [Double]?
        if let pick = target.pick, pick.figure {
            picture = PaperLayout.picture(document, page: pick.page, area: pick.rect)?.jpegData(compressionQuality: 0.88)
            box = [pick.rect.minX, pick.rect.minY, pick.rect.width, pick.rect.height].map(Double.init)
        }
        let index = target.pick?.page ?? target.page ?? page
        let excerpt = target.pick == nil ? (document.page(at: index)?.string ?? "") : ""
        asking = nil; askingPage = nil
        answer = model.ask(paper: paper, page: index, question: question, instruction: instruction,
                           quote: target.pick?.text, excerpt: excerpt, picture: picture, box: box)
    }
}

private struct AnswerID: Identifiable { let id: String }

struct AskTarget: Identifiable {
    var pick: PaperPick?
    var page: Int?
    var id: String { pick.map { "\($0.page)-\($0.text.hashValue)" } ?? "page-\(page ?? 0)" }
}

/// PDFKit keeps only the pages near the screen in memory, so a long paper scrolls as smoothly as a short one.
struct PaperPDFView: UIViewRepresentable {
    let document: PDFDocument
    let start: Int
    @Binding var page: Int
    var jump: (page: Int, token: Int)?
    var pick: PaperPick?
    let onTap: (Int, CGPoint) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    /// PDFKit picks its scale before the view has a size; fit the page width once the width is known.
    final class FittedView: PDFView {
        private var fittedWidth: CGFloat = 0
        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.width > 0, abs(bounds.width - fittedWidth) > 1, document != nil else { return }
            let wasFit = fittedWidth == 0 || abs(scaleFactor - minScaleFactor) < 0.01
            fittedWidth = bounds.width
            let fit = scaleFactorForSizeToFit
            guard fit > 0 else { return }
            let page = currentPage
            minScaleFactor = fit
            maxScaleFactor = fit * 6
            if wasFit { scaleFactor = fit }
            if let page, page != currentPage { go(to: page) }
        }
    }

    func makeUIView(context: Context) -> PDFView {
        let view = FittedView()
        view.backgroundColor = UIColor(Color.paper)
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.pageShadowsEnabled = true
        view.document = document
        view.autoScales = false
        context.coordinator.view = view
        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.delegate = context.coordinator
        view.addGestureRecognizer(tap)
        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.changed),
                                               name: .PDFViewPageChanged, object: view)
        let first = min(max(start, 0), document.pageCount - 1)
        DispatchQueue.main.async {
            if first > 0, context.coordinator.jumped == 0, let target = document.page(at: first) { view.go(to: target) }
            context.coordinator.waitForDoubleTaps(tap)
        }
        return view
    }

    func updateUIView(_ view: PDFView, context: Context) {
        context.coordinator.parent = self
        if let jump, jump.token != context.coordinator.jumped, let target = document.page(at: jump.page) {
            context.coordinator.jumped = jump.token
            view.go(to: target)
        }
        context.coordinator.mark(pick)
    }

    static func dismantleUIView(_ view: PDFView, coordinator: Coordinator) {
        NotificationCenter.default.removeObserver(coordinator)
        coordinator.mark(nil)
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PaperPDFView
        weak var view: PDFView?
        var jumped = 0
        private var marks: [(PDFPage, PDFAnnotation)] = []
        private var marked: PaperPick?
        init(_ parent: PaperPDFView) { self.parent = parent }

        @objc func changed() {
            guard let view, let page = view.currentPage, let document = view.document else { return }
            let index = document.index(for: page)
            if parent.page != index { parent.page = index }
        }

        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view, let document = view.document else { return }
            let point = gesture.location(in: view)
            guard let page = view.page(for: point, nearest: false) else { return }
            parent.onTap(document.index(for: page), view.convert(point, to: page))
        }

        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

        /// A double tap zooms; a single tap waits for it to fail first.
        func waitForDoubleTaps(_ tap: UITapGestureRecognizer) {
            func walk(_ v: UIView) {
                for g in v.gestureRecognizers ?? [] {
                    if let t = g as? UITapGestureRecognizer, t !== tap, t.numberOfTapsRequired == 2 { tap.require(toFail: t) }
                }
                v.subviews.forEach(walk)
            }
            if let view { walk(view) }
        }

        func mark(_ pick: PaperPick?) {
            guard pick != marked else { return }
            marked = pick
            for (page, annotation) in marks { page.removeAnnotation(annotation) }
            marks = []
            guard let pick, let page = view?.document?.page(at: pick.page) else { return }
            if pick.figure {
                let box = PDFAnnotation(bounds: pick.rect, forType: .square, withProperties: nil)
                box.color = UIColor(red: 0.75, green: 0.42, blue: 0.24, alpha: 0.9)
                box.interiorColor = UIColor(red: 0.95, green: 0.78, blue: 0.55, alpha: 0.12)
                let border = PDFBorder(); border.lineWidth = 1.5; box.border = border
                page.addAnnotation(box); marks.append((page, box))
            } else {
                for line in pick.lines {
                    let mark = PDFAnnotation(bounds: line.insetBy(dx: -1, dy: -1), forType: .highlight, withProperties: nil)
                    mark.color = UIColor(red: 0.98, green: 0.84, blue: 0.45, alpha: 0.45)
                    page.addAnnotation(mark); marks.append((page, mark))
                }
            }
        }
    }
}

// MARK: Text view

/// The paper as text, paragraph by paragraph, each with its Chinese below. Pages are read as they
/// scroll into view and paragraphs are translated one at a time, so a long paper stays light.
struct PaperTextView: View {
    @Environment(PhoneModel.self) private var model
    let document: PDFDocument
    let start: Int
    @Binding var page: Int
    @State private var queue = OneAtATime()
    @State private var visible: Set<Int> = []

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if PhoneTranslator.shared.state == .supported {
                        HStack {
                            Text("下载 iPhone 离线翻译后，不连 Mac 也能逐段看中文。").font(.footnote).foregroundStyle(Color.fine)
                            Spacer()
                            Button("下载") { Task { try? await PhoneTranslator.shared.prepare() } }.font(.footnote.bold())
                        }.padding(.top, 12)
                    } else if PhoneTranslator.shared.state == .unsupported && !model.online {
                        Text("这台 iPhone 不能离线翻译；连接 Mac 后逐段显示中文，译过的段落离线也能看。")
                            .font(.footnote).foregroundStyle(Color.fine).padding(.top, 12)
                    }
                    ForEach(0..<document.pageCount, id: \.self) { index in
                        PageText(document: document, index: index, queue: queue)
                            .id(index)
                            .onAppear { visible.insert(index); page = visible.min() ?? index }
                            .onDisappear { visible.remove(index); if let first = visible.min() { page = first } }
                    }
                }.padding(.horizontal, 18).padding(.bottom, 40)
            }
            .onAppear { proxy.scrollTo(start, anchor: .top) }
        }
    }
}

@MainActor final class OneAtATime {
    private var tail: Task<Void, Never>?
    func run<T: Sendable>(_ body: @escaping @MainActor () async throws -> T) async throws -> T {
        let previous = tail
        let job = Task { @MainActor () async throws -> T in
            _ = await previous?.value
            try Task.checkCancellation()
            return try await body()
        }
        tail = Task { _ = try? await job.value }
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }
}

private struct PageText: View {
    let document: PDFDocument
    let index: Int
    let queue: OneAtATime
    @State private var blocks: [PaperBlock]?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("第 \(index + 1) 页").font(.caption.weight(.semibold)).foregroundStyle(Color.fine).padding(.top, 22)
            if let blocks {
                if blocks.isEmpty { Text("这一页没有可读的文字").font(.footnote).foregroundStyle(Color.fine) }
                ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                    Paragraph(text: block.text, caption: block.caption != nil, queue: queue)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .onAppear { if blocks == nil { blocks = PaperLayout.blocks(document, index).filter { $0.text.count > 1 } } }
    }
}

private struct Paragraph: View {
    @Environment(PhoneModel.self) private var model
    let text: String
    let caption: Bool
    let queue: OneAtATime
    @State private var chinese: String?
    @State private var problem = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let chinese {
                Text(chinese).font(caption ? .callout.weight(.medium) : .body).lineSpacing(4).textSelection(.enabled)
            } else if !problem.isEmpty {
                Text(problem).font(.caption).foregroundStyle(Color.fine)
            }
            Text(text).font(chinese == nil ? .body : .footnote).foregroundStyle(chinese == nil ? Color.ink : Color.fine)
                .lineSpacing(2).textSelection(.enabled)
        }
        .task(id: "\(model.online)-\(PhoneTranslator.shared.state == .installed)") {
            guard chinese == nil, text.count > 3, text.contains(where: \.isLetter) else { return }
            problem = ""
            do { chinese = try await queue.run { try await model.translate(text) } }
            catch { if !Task.isCancelled && (model.online || PhoneTranslator.shared.state == .installed) { problem = error.localizedDescription } }
        }
    }
}

// MARK: 问 AI

private struct AskSheet: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let target: AskTarget
    let send: (String, String) -> Void
    @State private var question = ""

    private static let figurePrompt = "讲清这张图或表。先用一两句给结论，再把图拆成几个部分（按子图 (a)(b)… 或区域），每部分一个小标题，讲它画的是什么、怎么读、说明什么。"
    private static let topics: [(String, String)] = [
        ("讲讲这页", "请讲清本页核心观点，解释图表、公式和关键术语。"),
        ("推导公式", "把本页的关键公式逐步推导一遍，说明每个符号的含义和每一步的依据。"),
        ("看懂架构", "讲清本页描述的模型或系统架构：由哪些部分组成、数据怎么流动、为什么这样设计。"),
        ("怎么复现", "如果要复现本页的方法或实验，需要哪些数据、超参数和步骤？哪些细节原文没写清？"),
    ]

    var body: some View {
        let page = (target.pick?.page ?? target.page ?? 0) + 1
        let first: (String, String)? = target.pick.map {
            $0.figure ? ("讲讲这张图", Self.figurePrompt) : ("讲讲这段", "讲清这段话在说什么、为什么这样做，用一个具体例子说明，先给结论。")
        }
        let topics = (first.map { [$0] } ?? []) + Self.topics.dropFirst(first == nil ? 0 : 1)
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(target.pick?.figure == true ? "问 AI · 这张图" : target.pick != nil ? "问 AI · 这段" : "问 AI").font(.title3.bold())
                Spacer()
                Button("关闭") { dismiss() }
            }
            Text("第 \(page) 页 · 由\(model.researcherName)回答，使用其 AI 额度").font(.caption).foregroundStyle(Color.fine)
            if let quote = target.pick?.text {
                Text(quote.count > 160 ? quote.prefix(159) + "…" : quote).font(.footnote).padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading).background(Color.tan.opacity(0.35), in: RoundedRectangle(cornerRadius: 8))
            }
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 10) {
                ForEach(topics.prefix(4), id: \.0) { topic in
                    Button { send(topic.0, topic.1) } label: {
                        Text(topic.0).font(.subheadline.weight(.medium)).frame(maxWidth: .infinity, minHeight: 42)
                            .background(Color.page, in: RoundedRectangle(cornerRadius: 18))
                            .overlay(RoundedRectangle(cornerRadius: 18).stroke(Color.tan))
                    }.buttonStyle(.plain)
                }
            }
            HStack {
                TextField("或者直接问，例如：这里的 τ 指什么？", text: $question, axis: .vertical).lineLimit(1...4)
                    .padding(10).background(Color.tan.opacity(0.3), in: RoundedRectangle(cornerRadius: 10))
                Button("发送") {
                    let q = String(question.trimmingCharacters(in: .whitespacesAndNewlines).prefix(600))
                    send(q, q + "\n结合本页原文回答，用中文和 LaTeX，先给结论再解释。")
                }.font(.headline).disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            if !model.online { Text("Mac 离线，连接后才能提问").font(.footnote).foregroundStyle(.red) }
            Spacer(minLength: 0)
        }
        .padding(20).foregroundStyle(Color.ink).background(Color.paper.ignoresSafeArea())
        .disabled(!model.online)
    }
}

/// An answer reads like the paper's 解读: the asked figure on top, then the text, live while it is written.
struct AnswerSheet: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let paper: SavedPaper
    let id: String
    let document: PDFDocument?
    @State private var picture: UIImage?

    var body: some View {
        let ask = model.asks(for: paper.ev).first { $0.id == id }
        let live = model.studies[id] != nil
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(ask?.question ?? "问 AI").font(.headline).lineLimit(1)
                    Text("第 \((ask?.page ?? 0) + 1) 页 · " + (live ? "回答中 · " : "") + (model.studies[id]?.person ?? model.researcherName))
                        .font(.caption).foregroundStyle(Color.fine)
                }
                Spacer()
                Button("完成") { dismiss() }.frame(minHeight: 44)
            }.padding(.horizontal).padding(.top, 10)
            Divider()
            if let picture {
                Image(uiImage: picture).resizable().scaledToFit().frame(maxHeight: 220).padding(.horizontal).padding(.vertical, 8)
                Divider()
            }
            let text = ask.map { !$0.answer.isEmpty ? $0.answer : !$0.draft.isEmpty ? $0.draft
                : live ? "\(model.studies[id]?.person ?? "研究员") 正在读第 \($0.page + 1) 页…\n\n回答会在这里逐字出现。可以返回继续阅读。" : ($0.error.isEmpty ? "没有回答" : $0.error) } ?? "没有找到这条提问"
            Transcript(model: model, report: .init(id: "ask-" + id, r: "report", x: text))
        }
        .foregroundStyle(Color.ink).background(Color.paper.ignoresSafeArea())
        .presentationDragIndicator(.visible)
        .task {
            guard let ask, let box = ask.box, box.count == 4, let document else { return }
            picture = PaperLayout.picture(document, page: ask.page, area: CGRect(x: box[0], y: box[1], width: box[2], height: box[3]))
        }
    }
}

private struct AskList: View {
    @Environment(PhoneModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let paper: SavedPaper
    let open: (String) -> Void

    var body: some View {
        let asks = model.asks(for: paper.ev).reversed()
        VStack(spacing: 0) {
            HStack {
                Text("我的提问").font(.title3.bold())
                Spacer()
                Button("完成") { dismiss() }.frame(minHeight: 44)
            }.padding(.horizontal).padding(.top, 12)
            List {
                if asks.isEmpty { Text("点段落或图表，再点「问 AI」").foregroundStyle(Color.fine) }
                ForEach(Array(asks)) { ask in
                    Button { open(ask.id) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(ask.question).font(.body.weight(.medium))
                            Text("第 \(ask.page + 1) 页 · " + (model.studies[ask.id] != nil ? "回答中" : !ask.error.isEmpty ? ask.error : String(ask.answer.prefix(40))))
                                .font(.caption).foregroundStyle(Color.fine).lineLimit(1)
                        }
                    }.buttonStyle(.plain)
                    .swipeActions { Button("删除", role: .destructive) { model.forgetAsk(ask.id, ev: paper.ev) } }
                }
            }.listStyle(.plain).scrollContentBackground(.hidden)
        }.foregroundStyle(Color.ink).background(Color.paper.ignoresSafeArea())
    }
}
