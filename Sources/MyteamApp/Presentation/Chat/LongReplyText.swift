import SwiftUI

/// Lay out long stretches of headings and paragraphs as one selectable text view.
/// Keep the regular Markdown renderer for tables, lists, links, media and code.
struct LongReplyText: NSViewRepresentable {
    // A conversation switch can measure the same reply several times before
    // choosing a width. Share measurements, never the view or its selection.
    @MainActor final class Prose {
        let content: NSAttributedString
        var heights: [CGFloat: CGFloat] = [:]

        init(_ content: NSAttributedString) { self.content = content }
    }

    let text: Prose

    static func format(_ blocks: [ReplyDocument.Block], scale: CGFloat = 1) -> Prose? {
        guard blocks.count >= 24, blocks.allSatisfy({ block in
            guard !block.quote, block.depth == 0, case .text(let value, _) = block.content else { return false }
            return value.runs.allSatisfy {
                $0.link == nil && ($0.inlinePresentationIntent ?? []).isSubset(of: [.emphasized, .stronglyEmphasized])
            }
        }) else { return nil }

        let result = NSMutableAttributedString()
        let size: CGFloat = 14 * scale
        let ink = NSColor(Palette.ink)
        var previous = 0
        for block in blocks {
            guard case .text(let value, let level) = block.content else { return nil }
            if result.length > 0 { result.append(NSAttributedString(string: "\n")) }
            let style = NSMutableParagraphStyle()
            style.lineSpacing = size * 0.36
            style.paragraphSpacingBefore = level > 0 ? size * 1.25 : previous > 0 ? 7 * scale : size
            let points = size * MarkdownReply.headingScale(level)
            for run in value.runs {
                let intent = run.inlinePresentationIntent ?? []
                let weight: NSFont.Weight = intent.contains(.stronglyEmphasized) ? .bold : level > 0 ? .semibold : .regular
                var attributes: [NSAttributedString.Key: Any] = [
                    .paragraphStyle: style, .foregroundColor: ink, .font: NSFont.systemFont(ofSize: points, weight: weight)
                ]
                if intent.contains(.emphasized) { attributes[.obliqueness] = 0.2 }
                result.append(NSAttributedString(string: String(value[run.range].characters), attributes: attributes))
            }
            previous = level
        }
        MathFormula.resolve(result, size: size)
        return Prose(result)
    }

    func makeNSView(context: Context) -> NSTextView {
        let view = NSTextView(usingTextLayoutManager: false)
        view.drawsBackground = false
        view.isEditable = false
        view.isSelectable = true
        view.isVerticallyResizable = false
        view.textContainerInset = .zero
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.heightTracksTextView = false
        return view
    }

    func updateNSView(_ view: NSTextView, context: Context) {
        guard let storage = view.textStorage, !storage.isEqual(to: text.content) else { return }
        storage.setAttributedString(text.content)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        guard width > 0 else { return .zero }
        if let height = text.heights[width] { return CGSize(width: width, height: height) }
        // SwiftUI's tentative widths must never change the visible text container.
        let container = NSTextContainer(size: CGSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        let layout = NSLayoutManager()
        let storage = NSTextStorage(attributedString: text.content)
        storage.addLayoutManager(layout)
        layout.addTextContainer(container)
        layout.ensureLayout(for: container)
        let height = ceil(layout.usedRect(for: container).height)
        if text.heights.count >= 16 { text.heights.removeAll(keepingCapacity: true) }
        text.heights[width] = height
        return CGSize(width: width, height: height)
    }
}
