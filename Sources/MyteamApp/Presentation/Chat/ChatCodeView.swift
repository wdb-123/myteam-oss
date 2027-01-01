import SwiftUI

/// Code scrolls horizontally at its natural size. Plain-text diagrams reflow
/// to fit the reply, while the copy action always uses the original source.
@MainActor struct ChatCode {
    let source: String
    let language: String
    let text: NSAttributedString
    let graph: MermaidGraph?
    let flow: TextFlow?
    let size: CGSize
    static let header: CGFloat = 34
    static let font = NSFont.monospacedSystemFont(ofSize: ReplyDocument.Code.fontSize, weight: .regular)
    /// The natural height of the monospaced font. A fallback CJK font must not stretch a line.
    static let lineHeight: CGFloat = 16
    var height: CGFloat { Self.header + size.height + (flow == nil ? 12 : 0) }

    func height(for width: CGFloat) -> CGFloat {
        guard let flow else { return height }
        return Self.header + flow.layout(width: width).height
    }

    init(source: String, language: String, diagram: TextDiagram?) {
        self.source = source
        self.language = language
        let body = source.hasSuffix("\n") ? String(source.dropLast()) : source
        flow = diagram == nil ? TextFlow(body, language: language) : nil
        if let flow {
            graph = nil
            text = NSAttributedString(string: body)
            // The proposed width takes precedence over this intrinsic size.
            size = CGSize(width: 780, height: flow.layout(width: 808).height)
            return
        }
        let content = NSMutableAttributedString()
        if let diagram {
            for run in diagram.display.runs {
                let part = String(diagram.display[run.range].characters)
                content.append(NSAttributedString(string: part, attributes: [.kern: run.kern ?? 0, .font: Self.font]))
            }
        } else {
            content.append(Self.grid(body))
        }
        let style = NSMutableParagraphStyle()
        // Frames, arrows and trees connect line to line, like a terminal.
        style.lineSpacing = diagram != nil || Self.drawsLines(body) ? 0 : 3
        style.minimumLineHeight = Self.lineHeight
        style.maximumLineHeight = Self.lineHeight
        content.addAttributes([.paragraphStyle: style],
                              range: NSRange(location: 0, length: content.length))
        content.addAttribute(.foregroundColor, value: NSColor(Palette.ink), range: NSRange(location: 0, length: content.length))
        text = content
        graph = ["mermaid", "mmd"].contains(language.lowercased()) ? MermaidGraph(body) : nil
        if let graph {
            size = graph.size
        } else {
            let rect = content.boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
                                            options: [.usesLineFragmentOrigin, .usesFontLeading])
            size = CGSize(width: ceil(rect.width) + 4, height: max(16, ceil(rect.height)))
        }
    }

    static func drawsLines(_ text: String) -> Bool {
        text.unicodeScalars.contains { (0x2190...0x21FF).contains($0.value) || (0x2500...0x25FF).contains($0.value) }
    }

    /// Terminal cells: East Asian wide characters take two, everything else one.
    static func cells(_ character: Character) -> Int {
        guard let scalar = character.unicodeScalars.first else { return 1 }
        let v = scalar.value
        if v < 0x1100 { return 1 }
        if character.unicodeScalars.count > 1, scalar.properties.isEmojiPresentation || character.unicodeScalars.contains(where: { $0.value == 0xFE0F }) { return 2 }
        switch v {
        case 0x1100...0x115F, 0x2E80...0x303E, 0x3041...0x33FF, 0x3400...0x4DBF, 0x4E00...0x9FFF,
             0xA000...0xA4CF, 0xAC00...0xD7A3, 0xF900...0xFAFF, 0xFE10...0xFE19, 0xFE30...0xFE6F,
             0xFF00...0xFF60, 0xFFE0...0xFFE6, 0x1F300...0x1F64F, 0x1F900...0x1F9FF, 0x20000...0x3FFFD:
            return 2
        default:
            return scalar.properties.isEmojiPresentation ? 2 : 1
        }
    }

    private static var advances: [Character: CGFloat] = [:]
    /// A slightly larger CJK face fills more of its two cells, so text reads as words, not letters.
    static let wideFont = NSFont(name: "PingFangSC-Regular", size: ReplyDocument.Code.fontSize + 1) ?? font
    private static let unit = (" " as NSString).size(withAttributes: [.font: font]).width

    /// Glyphs from fallback fonts do not land on the monospaced grid. Adjust the
    /// advance after each one so columns written for a terminal still line up.
    static func grid(_ text: String) -> NSAttributedString {
        let result = NSMutableAttributedString(string: text, attributes: [.font: font])
        guard text.utf8.count <= 65_536, text.unicodeScalars.contains(where: { $0.value >= 0x80 }) else { return result }
        var offset = 0
        for character in text {
            let length = character.utf16.count
            defer { offset += length }
            guard character.unicodeScalars.first!.value >= 0x80, !character.isNewline else { continue }
            let cells = Self.cells(character)
            let face = cells == 2 && character.unicodeScalars.first!.properties.isEmojiPresentation == false ? wideFont : font
            if face !== font { result.addAttribute(.font, value: face, range: NSRange(location: offset, length: length)) }
            let width: CGFloat
            if let known = advances[character] { width = known } else {
                width = (String(character) as NSString).size(withAttributes: [.font: face]).width
                if advances.count < 4096 { advances[character] = width }
            }
            let kern = CGFloat(cells) * unit - width
            if abs(kern) > 0.01 { result.addAttribute(.kern, value: kern, range: NSRange(location: offset, length: length)) }
        }
        return result
    }
}

/// The same panel in SwiftUI replies and in the AppKit chat page.
struct CodeBlock: NSViewRepresentable {
    let code: ChatCode
    func makeNSView(context: Context) -> ChatCodeView { ChatCodeView(code, frame: .zero) }
    func updateNSView(_ view: ChatCodeView, context: Context) {}
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: ChatCodeView, context: Context) -> CGSize? {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? code.size.width + 28
        return CGSize(width: max(0, width), height: code.height(for: width))
    }
}

final class ChatCodeView: NSView {
    override var isFlipped: Bool { true }
    private let code: ChatCode
    private let button = NSButton()
    private let language: NSTextField
    private let content: NSView
    private var scroller: NSScrollView?

    init(_ code: ChatCode, frame: NSRect) {
        self.code = code
        let title = code.language.isEmpty ? "代码" : code.language
        language = NSTextField(labelWithString: code.flow.map { $0.wraps ? "流程图" : "关系图" } ?? title)
        if let flow = code.flow {
            content = TextFlowCanvas(flow, source: code.source)
        } else if let graph = code.graph {
            content = MermaidCanvas(graph)
        } else {
            let view = NSTextView(usingTextLayoutManager: false)
            view.drawsBackground = false
            view.isEditable = false
            view.isSelectable = true
            view.isVerticallyResizable = false
            view.isHorizontallyResizable = false
            view.textContainerInset = NSSize(width: 14, height: 0)
            view.textContainer?.lineFragmentPadding = 0
            view.textContainer?.widthTracksTextView = false
            view.textContainer?.containerSize = CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            view.textStorage?.setAttributedString(code.text)
            content = view
        }
        super.init(frame: frame)
        language.font = .systemFont(ofSize: 12, weight: .medium)
        language.textColor = NSColor(Palette.fine)
        addSubview(language)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = NSColor(Palette.fine)
        button.target = self
        button.action = #selector(copySource)
        updateIcon(copied: false)
        addSubview(button)
        layoutContent()
    }

    required init?(coder: NSCoder) { nil }

    override func layout() {
        super.layout()
        layoutContent()
    }

    private func layoutContent() {
        let width = bounds.width
        language.frame = NSRect(x: 12, y: 9, width: max(0, width - 52), height: 17)
        button.frame = NSRect(x: width - 36, y: 5, width: 25, height: 24)
        if code.flow != nil {
            content.frame = NSRect(x: 0, y: ChatCode.header, width: width, height: max(0, bounds.height - ChatCode.header))
            if content.superview !== self { addSubview(content) }
            content.needsDisplay = true
            return
        }
        let inner = NSSize(width: max(width, code.size.width + 28), height: code.size.height + 12)
        content.frame = NSRect(origin: .zero, size: inner)
        // Only a block wider than the chat gets its own horizontal scroller.
        if inner.width <= width + 0.5 {
            scroller?.documentView = nil
            scroller?.removeFromSuperview()
            scroller = nil
            if content.superview !== self { addSubview(content) }
            content.setFrameOrigin(NSPoint(x: 0, y: ChatCode.header))
        } else {
            let scroll = scroller ?? {
                let scroll = NSScrollView()
                scroll.drawsBackground = false
                scroll.hasHorizontalScroller = true
                scroll.hasVerticalScroller = false
                scroll.scrollerStyle = .overlay
                scroll.autohidesScrollers = true
                addSubview(scroll)
                scroller = scroll
                return scroll
            }()
            scroll.frame = NSRect(x: 0, y: ChatCode.header, width: width, height: inner.height)
            if scroll.documentView !== content { content.removeFromSuperview(); scroll.documentView = content }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(code.flow == nil ? Palette.ink.opacity(0.045) : Palette.page).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
    }

    private func updateIcon(copied: Bool) {
        let label = copied ? "已复制" : (code.flow == nil ? "复制代码" : "复制原文")
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.image = NSImage(systemSymbolName: copied ? "checkmark" : "doc.on.doc", accessibilityDescription: label)
    }

    @objc func copySource() {
        NSPasteboard.general.clearContents()
        updateIcon(copied: NSPasteboard.general.setString(code.source, forType: .string))
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.updateIcon(copied: false)
        }
    }
}
