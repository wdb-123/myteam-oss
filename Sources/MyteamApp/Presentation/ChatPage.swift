import SwiftUI

/// A chat page is a run of Markdown between media blocks.
/// Only measurements are shared. Selection and scrolling belong to each view.
@MainActor final class ChatPage {
    struct Part: Identifiable {
        let id: Int
        let page: ChatPage?
    }

    static func parts(_ blocks: [ReplyDocument.Block]) -> [Part] {
        var parts = [Part]()
        var start = 0
        func flush(_ end: Int) {
            guard end > start else { return }
            parts.append(Part(id: start, page: ChatPage(blocks, range: start..<end)))
        }
        for (i, block) in blocks.enumerated() {
            switch block.content {
            case .media:
                flush(i)
                parts.append(Part(id: i, page: nil))
                start = i + 1
            default: break
            }
        }
        flush(blocks.count)
        return parts
    }

    struct Row {
        let cells: [NSAttributedString]
        let inset: CGFloat
        let quote: Bool
        let gap: CGFloat
        let table: Int?
        let divider: Bool
        var code: ChatCode? = nil
    }

    struct Layout {
        let frames: [CGRect]
        let height: CGFloat
    }

    let rows: [Row]
    private var layouts = [CGFloat: Layout]()

    init(_ blocks: [ReplyDocument.Block], range: Range<Int>) {
        var rows = [Row]()
        for i in range {
            let block = blocks[i]
            let inset = CGFloat(max(0, block.depth - 1)) * 25.2 + (block.quote ? 18 : 0)
            let gap = i == 0 ? 0 : MarkdownReply.spacing(blocks[i-1], block, size: 14)
            switch block.content {
            case .text(let value, let level):
                let text = Self.styled(value, level: level, marker: block.marker)
                rows.append(Row(cells: [text], inset: inset, quote: block.quote, gap: gap, table: nil, divider: false))
            case .table(let columns, let data):
                for (index, row) in data.enumerated() {
                    let cells = zip(columns, row).map { col, cell in
                        Self.styled(cell, header: index == 0, alignment: col.alignment)
                    }
                    rows.append(Row(cells: cells, inset: inset, quote: block.quote, gap: index == 0 ? gap : 0,
                                    table: i, divider: index + 1 < data.count))
                }
            case .rule:
                rows.append(Row(cells: [], inset: inset, quote: block.quote, gap: gap, table: nil, divider: true))
            case .code(let code):
                rows.append(Row(cells: [], inset: inset, quote: block.quote, gap: gap, table: nil,
                                divider: false, code: code.panel))
            case .math(let token):
                let style = NSMutableParagraphStyle()
                style.alignment = .center
                let text = NSMutableAttributedString(string: String(token), attributes: [
                    .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor(Palette.ink), .paragraphStyle: style,
                ])
                MathFormula.resolve(text, size: 14)
                rows.append(Row(cells: [text], inset: inset, quote: block.quote, gap: gap, table: nil, divider: false))
            case .media: preconditionFailure("Media stays in SwiftUI")
            }
        }
        self.rows = rows
    }

    private static func styled(_ text: AttributedString, level: Int = 0, marker: String? = nil,
                               header: Bool = false, alignment: PresentationIntent.TableColumn.Alignment? = nil) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = alignment == nil ? 5 : 4
        if alignment == .right { style.alignment = .right }
        if alignment == .center { style.alignment = .center }
        let output = NSMutableAttributedString()
        let size = 14 * MarkdownReply.headingScale(level)
        if let marker {
            style.headIndent = 26
            style.tabStops = [NSTextTab(textAlignment: .left, location: 26)]
            output.append(NSAttributedString(string: marker + "\t", attributes: [
                .font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor(Palette.ink), .paragraphStyle: style
            ]))
        }
        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            let weight: NSFont.Weight = intent.contains(.stronglyEmphasized) ? .bold : header || level > 0 ? .semibold : .regular
            var attrs: [NSAttributedString.Key: Any] = [.paragraphStyle: style, .foregroundColor: NSColor(Palette.ink)]
            attrs[.font] = alignment == nil ? NSFont.systemFont(ofSize: size, weight: weight)
                                            : NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            if intent.contains(.code) {
                attrs[.font] = NSFont.monospacedSystemFont(ofSize: 13, weight: weight)
                attrs[.backgroundColor] = NSColor(Palette.ink.opacity(0.07))
            }
            if intent.contains(.emphasized) { attrs[.obliqueness] = 0.2 }
            if intent.contains(.strikethrough) { attrs[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            // ReplyDocument has already filtered non-web links.
            if let url = run.link { attrs[.link] = url; attrs[.foregroundColor] = NSColor(Palette.blue) }
            output.append(NSAttributedString(string: String(text[run.range].characters), attributes: attrs))
        }
        MathFormula.resolve(output, size: size)
        return output
    }

    func layout(width: CGFloat) -> Layout {
        if let existing = layouts[width] { return existing }
        var y: CGFloat = 0
        var frames = [CGRect]()
        let field = NSTextField(wrappingLabelWithString: "")
        for row in rows {
            y += row.gap
            let table = row.table != nil
            let columns = max(1, row.cells.count)
            let available = max(1, width - row.inset)
            let cellWidth = table ? max(108, floor(available / CGFloat(columns))) : available
            let contentWidth = max(1, cellWidth - (table ? 20 : 0))
            var height = row.code?.height ?? 1
            for cell in row.cells {
                field.attributedStringValue = cell
                let size = field.cell!.cellSize(forBounds: CGRect(x: 0, y: 0, width: contentWidth, height: 1000000))
                height = max(height, ceil(size.height))
            }
            if table { height += row.divider ? 15 : 14 }
            frames.append(CGRect(x: row.inset, y: y, width: cellWidth * CGFloat(columns), height: height))
            y += height
        }
        let layout = Layout(frames: frames, height: y)
        if layouts.count >= 12 { layouts.removeAll(keepingCapacity: true) }
        layouts[width] = layout
        return layout
    }
}
