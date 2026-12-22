import SwiftUI

/// Size code once, independently of the chat width. A narrow window scrolls
/// horizontally without wrapping, changing the row height or modifying the copy.
@MainActor struct ChatCode {
    let source: String
    let language: String
    let text: NSAttributedString
    let size: CGSize
    static let header: CGFloat = 34
    var height: CGFloat { Self.header + size.height + 12 }

    init(_ code: ReplyDocument.Code) {
        source = code.source
        language = code.language
        let content = NSMutableAttributedString()
        if let diagram = code.diagram {
            for run in diagram.display.runs {
                let part = String(diagram.display[run.range].characters)
                content.append(NSAttributedString(string: part, attributes: [.kern: run.kern ?? 0]))
            }
        } else {
            content.append(NSAttributedString(string: source.hasSuffix("\n") ? String(source.dropLast()) : source))
        }
        let style = NSMutableParagraphStyle()
        style.lineSpacing = code.diagram == nil ? 4 : 1
        let font = NSFont.monospacedSystemFont(ofSize: ReplyDocument.Code.fontSize, weight: .regular)
        content.addAttributes([.paragraphStyle: style, .font: font, .foregroundColor: NSColor(Palette.ink)],
                              range: NSRange(location: 0, length: content.length))
        text = content
        let rect = content.boundingRect(with: CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude),
                                        options: [.usesLineFragmentOrigin, .usesFontLeading])
        size = CGSize(width: ceil(rect.width) + 4, height: max(16, ceil(rect.height)))
    }
}

final class ChatCodeView: NSView {
    override var isFlipped: Bool { true }
    private let code: ChatCode
    private let button = NSButton()

    init(_ code: ChatCode, frame: NSRect) {
        self.code = code
        super.init(frame: frame)
        let language = NSTextField(labelWithString: code.language)
        language.font = .systemFont(ofSize: 12, weight: .medium)
        language.textColor = NSColor(Palette.fine)
        language.frame = NSRect(x: 12, y: 9, width: max(0, frame.width - 52), height: 17)
        addSubview(language)
        button.frame = NSRect(x: frame.width - 36, y: 5, width: 25, height: 24)
        button.isBordered = false
        button.imagePosition = .imageOnly
        button.contentTintColor = NSColor(Palette.fine)
        button.target = self
        button.action = #selector(copySource)
        updateIcon(copied: false)
        addSubview(button)

        let view = NSTextView(usingTextLayoutManager: false)
        view.drawsBackground = false
        view.isEditable = false
        view.isSelectable = true
        view.isVerticallyResizable = false
        view.textContainerInset = NSSize(width: 14, height: 0)
        view.textContainer?.lineFragmentPadding = 0
        view.frame = NSRect(x: 0, y: 0, width: max(frame.width, code.size.width + 28), height: code.size.height + 12)
        view.textStorage?.setAttributedString(code.text)
        if view.frame.width <= frame.width {
            view.setFrameOrigin(NSPoint(x: 0, y: ChatCode.header))
            addSubview(view)
            return
        }
        let scroller = NSScrollView(frame: NSRect(x: 0, y: ChatCode.header, width: frame.width, height: view.frame.height))
        scroller.drawsBackground = false
        scroller.hasHorizontalScroller = true
        scroller.scrollerStyle = .overlay
        scroller.autohidesScrollers = true
        scroller.documentView = view
        addSubview(scroller)
    }

    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        NSColor(Palette.ink.opacity(0.045)).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 12, yRadius: 12).fill()
    }

    private func updateIcon(copied: Bool) {
        let label = copied ? "已复制" : "复制代码"
        button.toolTip = label
        button.setAccessibilityLabel(label)
        button.image = NSImage(systemSymbolName: copied ? "checkmark" : "doc.on.doc", accessibilityDescription: label)
    }

    @objc private func copySource() {
        NSPasteboard.general.clearContents()
        updateIcon(copied: NSPasteboard.general.setString(code.source, forType: .string))
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(2))
            self?.updateIcon(copied: false)
        }
    }
}
