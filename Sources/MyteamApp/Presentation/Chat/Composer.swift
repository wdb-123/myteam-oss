import SwiftUI
import MyteamCore
import UniformTypeIdentifiers

private let gifPasteboardType = NSPasteboard.PasteboardType(UTType.gif.identifier)

/// The small command palette shown while the user types a slash command.
/// It deliberately stays local and cheap: command names are static and no
/// history search runs until the command is submitted.
struct SlashCommand: Identifiable {
    let id: String
    let label: String
    let detail: String
    let insert: String
    let symbol: String
    let section: String
}

/// The single source of truth for slash commands. Add future commands here;
/// the composer, filtering and keyboard completion stay unchanged.
enum SlashCommandRegistry {
    static let all: [SlashCommand] = [
        SlashCommand(id: "find", label: "/find", detail: "查找项目和原始会话上下文", insert: "/find ", symbol: "magnifyingglass", section: "上下文"),
        SlashCommand(id: "branch", label: "/branch", detail: "选一轮历史对话，换 Agent 开新分支", insert: "/branch ", symbol: "arrow.triangle.branch", section: "上下文"),
        SlashCommand(id: "projects", label: "/projects", detail: "查找本地项目，可加名称或物料关键词", insert: "/projects ", symbol: "folder", section: "上下文"),
        SlashCommand(id: "desktop", label: "/desktop", detail: "远程桌面：直接连接一台电脑的 VNC 画面并操作", insert: "/desktop", symbol: "desktopcomputer", section: "设备管理"),
        SlashCommand(id: "summary", label: "/summary today", detail: "让今天活跃的每个 Agent 写日报和待办", insert: "/summary today", symbol: "list.bullet.clipboard", section: "上下文"),
        SlashCommand(id: "summaryyesterday", label: "/summary yesterday", detail: "让昨天活跃的每个 Agent 写日报和待办", insert: "/summary yesterday", symbol: "clock.arrow.circlepath", section: "上下文")
    ]
}

extension AppStore {
    private var slashCommands: [SlashCommand] {
        let missing = PluginCatalog.all.filter { !has($0.manifest.id) }.reduce(into: Set<String>()) { $0.formUnion($1.commands) }
        return SlashCommandRegistry.all.filter {
            if missing.contains($0.id) { return false }
            return switch $0.id {
            case "branch": live && !personalOnly
            case "desktop": live && attachments.isEmpty && draftReferences.isEmpty
            case "projects": live && chat.activeBranch == nil && attachments.isEmpty && draftReferences.isEmpty
            case "summary", "summaryyesterday": live && chat.activeBranch == nil && attachments.isEmpty && draftReferences.isEmpty && (groupFilter == nil || personalOnly)
            default: true
            }
        }
    }

    /// The current slash token, including commands after an @ mention.
    var slashCommandQuery: String? {
        guard !commandNavigation.dismissed else { return nil }
        guard let slash = draft.lastIndex(of: "/") else { return nil }
        let before = draft[..<slash]
        if let last = before.last, !last.isWhitespace && last != "@" && last != "＠" { return nil }
        let token = draft[draft.index(after: slash)...]
        guard !token.contains(where: { $0.isWhitespace || $0.isNewline }) else { return nil }
        return String(token).lowercased()
    }

    var slashCommandCandidates: [SlashCommand] {
        guard let query = slashCommandQuery else { return [] }
        return slashCommands.filter { query.isEmpty || $0.id.hasPrefix(query) } + skillCommands(query)
    }

    /// `/plugin:skill` of installed packages, found by either name.
    private func skillCommands(_ query: String) -> [SlashCommand] {
        skillPackages.flatMap { package in
            package.skills.compactMap { skill in
                let call = package.name + ":" + skill.name
                guard live, !personalOnly, query.isEmpty || call.lowercased().hasPrefix(query) || skill.name.lowercased().hasPrefix(query) else { return nil }
                return SlashCommand(id: call.lowercased(), label: "/" + call, detail: skill.summary, insert: "/" + call + " ", symbol: "puzzlepiece.extension", section: "插件技能")
            }
        }
    }

    var branchCommand: Range<String.Index>? {
        guard live, !personalOnly, let mark = draft.range(of: "/branch", options: [.caseInsensitive, .backwards]),
              draft[..<mark.lowerBound].last?.isWhitespace != false,
              draft[mark.upperBound...].first?.isWhitespace != false else { return nil }
        return mark
    }

    var findCommandQuery: String? {
        guard !commandNavigation.dismissed else { return nil }
        guard let mark = branchCommand ?? draft.range(of: "/find", options: [.caseInsensitive, .backwards]) else { return nil }
        let before = draft[..<mark.lowerBound]
        if let last = before.last, !last.isWhitespace && last != "@" && last != "＠" { return nil }
        let rest = draft[mark.upperBound...]
        guard rest.isEmpty || rest.first?.isWhitespace == true else { return nil }
        return String(rest).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var commandRows: [CommandPaletteNavigation.Row] {
        slashCommandCandidates.map { .command($0.id) }
    }

    func completeSlashCommand(_ command: SlashCommand) {
        guard let slash = draft.lastIndex(of: "/") else { return }
        draft.replaceSubrange(slash..., with: command.insert)
    }

    func selectFindSession(_ entry: CatalogEntry) {
        if let mark = branchCommand {
            chat.branchRequest = BranchRequest(source: .catalog(entry), title: entry.session.title,
                                          prefill: String(draft[..<mark.lowerBound]))
            return
        }
        guard let mark = draft.range(of: "/find", options: [.caseInsensitive, .backwards]), addReference(ConversationReference(entry)) else { return }
        // Keep the actual message and selected recipient. A reference is a
        // separate chip, so editing the text cannot change its identity.
        draft.removeSubrange(mark.lowerBound...)
        commandNavigation.dismiss()
    }

    /// The text editor is always the first responder. Menus use the same row
    /// IDs as the keyboard, so arrow navigation cannot accidentally send.
    @discardableResult func handlePaletteKey(_ key: CommandPaletteNavigation.Key) -> Bool {
        let commands = slashCommandCandidates
        if !commands.isEmpty {
            if case .command(let id) = commandNavigation.handle(key, rows: commands.map { .command($0.id) }),
               let command = commands.first(where: { $0.id == id }) {
                completeSlashCommand(command)
            }
            return true
        }
        guard let query = findCommandQuery else { return false }
        let groups = findGroups(query: query)
        let projects = groups.map(\.navigationProject)
        let open = !query.isEmpty
        let rows = commandNavigation.visibleRows(projects, defaultOpen: open)
        if case .session(let project, let id) = commandNavigation.handle(key, rows: rows, projects: projects, defaultOpen: open),
           let entry = groups.first(where: { $0.id == project })?.sessions.first(where: { $0.id == id }) {
            selectFindSession(entry)
        }
        return true
    }

    @discardableResult func dismissPalette() -> Bool {
        guard !slashCommandCandidates.isEmpty || findCommandQuery != nil else { return false }
        commandNavigation.dismiss()
        return true
    }
}

struct ConversationReferenceStrip: View {
    let store: AppStore
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(store.draftReferences) { ref in
                    HStack(spacing: 6) {
                        Image(systemName: "bubble.left.and.bubble.right")
                        Text(ref.title).lineLimit(1).truncationMode(.middle)
                        Button { store.removeReference(ref.id) } label: { Image(systemName: "xmark.circle.fill") }
                            .buttonStyle(.plain).accessibilityLabel("移除参考对话")
                    }.scaledFont(.callout).foregroundStyle(Palette.blue)
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(Palette.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
                        .help("参考对话 · \(ref.engine.rawValue) · \(ref.project)")
                        .frame(maxWidth: 420)
                }
            }.padding(.horizontal, 9)
        }
    }
}

@MainActor extension AppStore {
    func importFiles(_ urls: [URL]) {
        guard urls.count + attachments.count <= 6 else { warning = "单条消息最多 6 个附件。"; return }
        do { try attach(urls.map { try ChatFile(url:$0) }) }
        catch { warning = error.localizedDescription }
    }

    func chooseFiles() {
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        picker.resolvesAliases = false
        picker.message = "可选择 Word（.docx）、文字型 PDF、图片、GIF、视频（MP4/MOV/M4V，最多 32 MB）、源码或文本。视频只发封面，GIF 只发首帧。Word 和 PDF 只提取文字，不发送内嵌图片。"
        if picker.runModal() == .OK { importFiles(picker.urls) }
    }

    func receive(_ board: NSPasteboard) -> Bool {
        guard live else { return false }
        if let urls = board.readObjects(forClasses:[NSURL.self], options:[.urlReadingFileURLsOnly:true]) as? [URL], !urls.isEmpty {
            importFiles(urls)
            return true
        }
        if let data = board.data(forType: gifPasteboardType) {
            do { try attach([ChatFile(name:"动图-\(attachments.count + 1).gif", data:data)]) }
            catch { warning = error.localizedDescription }
            return true
        }
        guard let type = board.availableType(from:[.png,.tiff]), let bytes = board.data(forType:type) else { return false }
        do {
            guard bytes.count <= 64 * 1024 * 1024,
                  let png = type == .png ? bytes : NSBitmapImageRep(data:bytes)?.representation(using:.png, properties:[:])
            else { throw ClientError("剪贴板图片过大或无法解析。") }
            try attach([ChatFile(name:"截图-\(attachments.count + 1).png",data:png)])
        } catch { warning = error.localizedDescription }
        return true
    }
}

final class MessageView: NSTextView {
    weak var store: AppStore?
    var pasteboardProvider: () -> NSPasteboard = { .general }

    // The plain-text editor accepts images as separate draft attachments.
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(paste(_:)), isEditable, store?.live == true,
           pasteboardProvider().availableType(from: [.fileURL, gifPasteboardType, .png, .tiff]) != nil {
            return true
        }
        return super.validateMenuItem(menuItem)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if window?.firstResponder === self, isEditable,
           event.modifierFlags.intersection([.command, .option, .control, .shift]) == [.command],
           event.charactersIgnoringModifiers?.lowercased() == "v",
           store?.receive(pasteboardProvider()) == true {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    override func paste(_ sender: Any?) {
        guard isEditable else { return }
        if store?.receive(pasteboardProvider()) != true { super.pasteAsPlainText(sender) }
    }
    override func keyDown(with event: NSEvent) {
        guard isEditable else { super.keyDown(with: event); return }
        if !hasMarkedText(), event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            let key: CommandPaletteNavigation.Key?
            switch event.keyCode {
            case 126: key = .up
            case 125: key = .down
            case 123: key = .left
            case 124: key = .right
            case 36, 76: key = .confirm
            case 53:
                if store?.dismissPalette() == true { return }
                key = nil
            default: key = nil
            }
            if let key, store?.handlePaletteKey(key) == true { return }
        }
        if [36,76].contains(event.keyCode), !hasMarkedText() {
            if event.modifierFlags.contains(.shift) { insertNewlineIgnoringFieldEditor(self) }
            else { store?.send() }
            return
        }
        super.keyDown(with:event)
    }
    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        if store?.live == true, sender.draggingPasteboard.availableType(from:[.fileURL,gifPasteboardType,.png,.tiff]) != nil { return .copy }
        return super.draggingEntered(sender)
    }
    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        if store?.receive(sender.draggingPasteboard) == true { return true }
        return super.performDragOperation(sender)
    }
}

struct Composer: NSViewRepresentable {
    let store: AppStore
    let text: String
    @Binding var focus: Bool
    let enabled: Bool
    @Environment(\.textScale) private var textScale
    private var points: CGFloat { 14 * textScale }

    final class Coordinator: NSObject, NSTextViewDelegate {
        func textDidChange(_ notification: Notification) {
            guard let editor = notification.object as? MessageView, !editor.hasMarkedText() else { return }
            editor.store?.draft = editor.string
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        let view = MessageView(frame:NSRect(x:0,y:0,width:scroll.contentSize.width,height:44))
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.textContainer?.widthTracksTextView = true
        view.textContainerInset = NSSize(width:4,height:7)
        view.font = .systemFont(ofSize:points)
        view.drawsBackground = false
        view.store = store
        view.delegate = context.coordinator
        view.setAccessibilityIdentifier("group-composer")
        view.setAccessibilityLabel("群聊输入；回车预览，Shift 回车换行")
        scroll.documentView = view
        view.registerForDraggedTypes(view.registeredDraggedTypes + [.fileURL,gifPasteboardType,.png,.tiff])
        return scroll
    }
    /// Grows with the text from one line to about six, then scrolls.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 40, width.isFinite else { return nil }
        let line: CGFloat = (17 * textScale).rounded(.up)
        var height = line
        if text.utf16.count > 2_000 { height = line * 6 } else if !text.isEmpty {
            let shown = text.hasSuffix("\n") ? text + " " : text
            height = (shown as NSString).boundingRect(with: NSSize(width: width - 18, height: .greatestFiniteMagnitude),
                                                      options: [.usesLineFragmentOrigin, .usesFontLeading],
                                                      attributes: [.font: NSFont.systemFont(ofSize: points)]).height.rounded(.up)
        }
        return CGSize(width: width, height: min(line * 6, max(line, height)) + 15)
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? MessageView else { return }
        if view.font?.pointSize != points { view.font = .systemFont(ofSize: points) }
        if view.isEditable != enabled {
            if !enabled, view.window?.firstResponder === view { view.window?.makeFirstResponder(nil) }
            view.isEditable = enabled
        }
        if !view.hasMarkedText(), view.string != text {
            view.string = text
            view.undoManager?.removeAllActions(withTarget:view)
            view.setSelectedRange(NSRange(location:(text as NSString).length,length:0))
            view.scrollToEndOfDocument(nil)
        }
        styleMemoryLink(in: view, text: text)
        if focus && enabled {
            DispatchQueue.main.async {
                guard view.isEditable else { return }
                view.window?.makeFirstResponder(view)
                focus = false
            }
        }
    }

    /// Selected `/find` memories look like context links instead of ordinary
    /// prose, while the underlying value remains editable plain text.
    private func styleMemoryLink(in view: MessageView, text: String) {
        guard let storage = view.textStorage else { return }
        let full = NSRange(location: 0, length: (text as NSString).length)
        storage.beginEditing()
        storage.setAttributes([
            .font: NSFont.systemFont(ofSize: points),
            .foregroundColor: NSColor.labelColor
        ], range: full)
        if let slash = text.range(of: "/find ", options: [.caseInsensitive]),
           text.distance(from: slash.upperBound, to: text.endIndex) > 0 {
            let titleStart = slash.upperBound
            let title = String(text[titleStart...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !title.isEmpty, store.catalog.contains(where: { $0.session.title == title }) {
                let start = text.distance(from: text.startIndex, to: titleStart)
                let range = NSRange(location: start, length: (title as NSString).length)
                storage.addAttributes([
                    .foregroundColor: NSColor.linkColor,
                    .underlineStyle: NSUnderlineStyle.single.rawValue
                ], range: range)
            }
        }
        storage.endEditing()
    }
}

struct SlashCommandMenu: View {
    let store: AppStore
    let commands: [SlashCommand]
    let onSelect: (SlashCommand) -> Void

    var body: some View {
        let highlighted = store.commandNavigation.highlighted(in: store.commandRows)
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(commands) { command in
                let row = CommandPaletteNavigation.Row.command(command.id)
                Button {
                    onSelect(command)
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: command.symbol).frame(width: 24).foregroundStyle(Palette.fine)
                        Text(command.label).scaledFont(.system(.body, design: .monospaced)).fontWeight(.semibold)
                        Text(command.detail).foregroundStyle(Palette.fine).lineLimit(1)
                        Spacer(minLength: 12)
                        if highlighted == row { Text("回车").scaledFont(.caption).foregroundStyle(Palette.fine) }
                    }
                    .padding(.horizontal, 10).padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.plain)
                .background(highlighted == row ? Palette.tan.opacity(0.55) : .clear, in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
                .id(row)
            }
                }
            }.frame(height: min(220, CGFloat(commands.count) * 34))
            .onChange(of: highlighted) { _, row in if let row { reader.scrollTo(row) } }
        }
        .padding(3)
        // The palette is a popover for the whole composer, not a narrow
        // content-sized menu.  Keeping it full-width lets it cover the
        // conversation above without changing the input's layout.
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).stroke(Palette.rule.opacity(0.7)) }
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("斜杠命令候选")
    }
}

struct FindProjectGroup: Identifiable {
    let id: String
    let title: String
    let sessions: [CatalogEntry]
    var navigationProject: CommandPaletteNavigation.Project {
        .init(id: id, sessions: sessions.map(\.id))
    }
}

extension AppStore {
    func findGroups(query: String) -> [FindProjectGroup] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let branching = branchCommand != nil
        let filtered = catalog.filter { item in
            guard !personalOnly || (item.kept > 0 && business.canDiscover(item, role: workspace.secretary)) else { return false }
            guard !needle.isEmpty else { return true }
            return item.session.title.lowercased().contains(needle)
                || item.session.engine.rawValue.lowercased().contains(needle)
                || item.session.folder.lowercased().contains(needle)
                || (item.filed ?? "").lowercased().contains(needle)
                || item.session.glimpse.contains { $0.lowercased().contains(needle) }
        }
        let grouped = Dictionary(grouping: filtered) { item in item.filed ?? item.session.folder }
        return grouped.map { key, items in
            FindProjectGroup(id: key, title: key.isEmpty ? "未记录项目" : key,
                             sessions: Array(items.sorted { $0.session.changed > $1.session.changed }.prefix(branching ? Int.max : 6)))
        }
        .sorted {
            let first = $0.sessions.first?.session.changed ?? .distantPast
            let second = $1.sessions.first?.session.changed ?? .distantPast
            return first == second ? $0.id < $1.id : first > second
        }
        .prefix(branching ? Int.max : 8).map { $0 }
    }
}

struct FindProjectPicker: View {
    let store: AppStore
    let query: String
    let onSelect: (CatalogEntry) -> Void

    var body: some View {
        let groups = store.findGroups(query: query)
        let defaultOpen = !query.isEmpty
        let rows = store.commandNavigation.visibleRows(groups.map(\.navigationProject), defaultOpen: defaultOpen)
        let highlighted = store.commandNavigation.highlighted(in: rows)
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Label(store.branchCommand == nil ? "项目与对话" : "选择分支起点", systemImage: "folder.fill").scaledFont(.headline)
                Text(query.isEmpty ? "选择一个会话继续查找" : "匹配“\(query)”").foregroundStyle(Palette.fine)
                Spacer()
                if store.catalogBusy { ProgressView().controlSize(.small) }
            }
            if groups.isEmpty {
                Text(store.catalogBusy && store.catalog.isEmpty ? "正在读取本机的 Codex、Cursor 和 Claude 会话…" : "没有匹配的项目或对话")
                    .foregroundStyle(Palette.fine).padding(.vertical, 8)
            } else {
                ScrollViewReader { reader in
                ScrollView(.vertical) {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(groups) { group in
                            let open = store.commandNavigation.isExpanded(group.id, defaultOpen: defaultOpen)
                            let projectRow = CommandPaletteNavigation.Row.project(group.id)
                            Button {
                                store.commandNavigation.toggle(group.id, defaultOpen: defaultOpen)
                            } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: open ? "chevron.down" : "chevron.right")
                                        .scaledFont(.caption.weight(.bold)).frame(width: 14)
                                    Image(systemName: "folder.fill").foregroundStyle(Palette.fine)
                                    Text("\(group.title) · \(group.sessions.count) 条对话")
                                        .scaledFont(.callout.weight(.semibold)).lineLimit(1)
                                    Spacer()
                                }
                                .padding(.horizontal, 7).padding(.vertical, 6)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            }.buttonStyle(.plain).contentShape(Rectangle())
                                .background(highlighted == projectRow ? Palette.tan.opacity(0.55) : .clear, in: RoundedRectangle(cornerRadius: 7))
                                .id(projectRow)
                            if open {
                                ForEach(group.sessions) { item in
                                    let row = CommandPaletteNavigation.Row.session(project: group.id, id: item.id)
                                    Button { onSelect(item) } label: {
                                        HStack(spacing: 7) {
                                            Image(systemName: "bubble.left.and.bubble.right").foregroundStyle(Palette.blue)
                                            Text(item.session.title).lineLimit(1)
                                            Text("· \(item.kept) 轮 · \(item.session.engine.rawValue)")
                                                .scaledFont(.caption).foregroundStyle(Palette.fine).lineLimit(1)
                                            Spacer()
                                            Text(store.branchCommand == nil ? "选用" : "开分支").scaledFont(.caption).foregroundStyle(Palette.fine)
                                        }
                                        .padding(.leading, 30).padding(.trailing, 8).padding(.vertical, 5)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    }.buttonStyle(.plain).contentShape(Rectangle())
                                        .background(highlighted == row ? Palette.tan.opacity(0.55) : .clear, in: RoundedRectangle(cornerRadius: 7))
                                        .id(row)
                                }
                            }
                        }
                    }
                // A popover has an unconstrained vertical proposal. Without
                // a minimum, SwiftUI collapses this ScrollView to zero and
                // leaves only the header visible even when the SQLite query
                // returned projects.
                }.frame(minHeight: 44, maxHeight: 220)
                .onChange(of: highlighted) { _, row in if let row { reader.scrollTo(row) } }
                }
            }
        }
        // Match the chat input width so project/session results are easy to
        // scan and the popover can cover the conversation behind it.
        .padding(9).frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.paper, in: RoundedRectangle(cornerRadius: 9))
        .overlay { RoundedRectangle(cornerRadius: 9).stroke(Palette.rule.opacity(0.7)) }
        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
        .accessibilityElement(children: .contain).accessibilityLabel("项目和对话列表")
        // Loading the directory is a cheap SQLite read. It fixes the case
        // where the popover opens before the background transcript refresh has
        // published its updated catalog, without scanning any transcripts.
        .task {
            // Make the picker self-contained: read the already-indexed rows
            // into local view state before rendering the result list. This is
            // a cheap SQLite directory read and avoids depending on a parent
            // view re-render while the popover is already open.
            if store.catalog.isEmpty { store.loadCatalog() }
        }
    }
}

struct AttachmentStrip: View {
    let store: AppStore

    var body: some View {
        let items = store.attachments
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 10) {
                    ForEach(items) { item in
                        if item.visual {
                            Group {
                                if item.video {
                                    ReplyMovie(source: .attachment(item, store), title: item.label, compact: true)
                                } else { AttachmentThumbnail(store: store, item: item) }
                            }
                                .overlay(alignment: .bottomTrailing) {
                                    if let motion = item.motion {
                                        Text(motion == .video ? "仅发封面" : "仅发首帧")
                                            .scaledFont(.system(size: 10)).foregroundStyle(.white)
                                            .padding(.horizontal, 4).padding(.vertical, 2)
                                            .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 5))
                                            .padding(3).allowsHitTesting(false)
                                    }
                                }
                                .overlay(alignment: .topTrailing) {
                                    removeButton(item).offset(x: 7, y: -7)
                                }
                                .padding(.trailing, 4)
                        } else {
                            HStack(spacing: 5) {
                                Image(systemName: "doc.text")
                                Text(item.label).lineLimit(1).truncationMode(.middle).frame(maxWidth: 145)
                                removeButton(item)
                            }
                            .padding(.leading, 9).padding(.trailing, 3).frame(height: 36)
                            .background(Palette.tan, in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }.padding(.horizontal, 12).padding(.vertical, items.contains(where: \.visual) ? 7 : 2)
            }
            .onChange(of: items.last?.id) { _, id in
                if let id { reader.scrollTo(id, anchor: .trailing) }
            }
        }
        .frame(height: items.contains(where: \.visual) ? 80 : 40)
    }

    private func removeButton(_ item: ChatAttachment) -> some View {
        let title = item.image ? "移除图片" : "移除 \(item.name)"
        return Button {
            store.updateFiles(store.attachments.filter { $0.id != item.id })
        } label: {
            Image(systemName: "xmark.circle.fill")
                .symbolRenderingMode(.palette).foregroundStyle(.white, Palette.ink)
                .scaledFont(.system(size: 17))
                .background(.white, in: Circle())
                .frame(width: 24, height: 24).contentShape(Rectangle())
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
}

/// An image is its own label. Use the same verified source and zoom viewer as sent messages.
struct AttachmentThumbnail: View {
    let store: AppStore
    let item: ChatAttachment
    @State private var picture: ReplyPicture.Picture?
    @State private var failed = false
    @State private var expanded = false

    private var source: ReplyPicture.Source { .attachment(item, store) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 9, style: .continuous)
        Group {
            if let picture {
                let preview = picture.preview
                let ratio = CGFloat(preview.width) / CGFloat(preview.height)
                Button { expanded = true } label: {
                    ChatImage(frame: preview, animation: picture.animation)
                        .frame(width: min(176, max(64, 66 * ratio)), height: 66, alignment: .top)
                        .clipShape(shape)
                        .overlay(alignment: item.motion == nil ? .bottomLeading : .topLeading) {
                            Image(systemName: "checkmark.circle.fill")
                                .symbolRenderingMode(.palette).foregroundStyle(.white, Color(red: 0.14, green: 0.49, blue: 0.31))
                                .scaledFont(.system(size: 15)).background(.white, in: Circle())
                                .padding(4)
                        }
                        .contentShape(shape)
                }
                .buttonStyle(.plain).help("图片已添加，点击放大")
                .accessibilityLabel("预览已添加的图片")
                .sheet(isPresented: $expanded) {
                    VStack {
                        HStack {
                            Text("图片预览").scaledFont(.headline)
                            Spacer()
                            Button("关闭") { expanded = false }.keyboardShortcut(.cancelAction)
                        }
                        LargePicture(source: source, preview: preview, animation: picture.animation)
                    }.padding().frame(width: 760, height: 560)
                }
            } else if failed {
                Label("无法预览", systemImage: "photo.badge.exclamationmark")
                    .scaledFont(.caption).foregroundStyle(Palette.fine).frame(width: 104, height: 66)
            } else {
                ProgressView().controlSize(.small).frame(width: 66, height: 66)
            }
        }
        .background(Palette.page, in: shape)
        .overlay { shape.strokeBorder(Palette.rule.opacity(0.5)).allowsHitTesting(false) }
        .task(id: item.id) {
            let image = await source.load(maxPixels: 480)
            guard !Task.isCancelled else { return }
            picture = image
            failed = image == nil
        }
    }
}
