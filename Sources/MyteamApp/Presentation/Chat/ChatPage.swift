import SwiftUI
import MyteamCore

/// A chat page is a run of Markdown between media blocks.
/// Only measurements are shared. Selection and scrolling belong to each view.
@MainActor final class ChatPage {
    struct Part: Identifiable {
        let id: Int
        let page: ChatPage?
    }

    static func parts(_ blocks: [ReplyDocument.Block], scale: CGFloat = 1) -> [Part] {
        var parts = [Part]()
        var start = 0
        func flush(_ end: Int) {
            guard end > start else { return }
            parts.append(Part(id: start, page: ChatPage(blocks, range: start..<end, scale: scale)))
        }
        // AppKit labels open links with the default browser. Route paper links
        // through the same SwiftUI OpenURLAction even inside expanded reports.
        func hasPaper(_ text: AttributedString) -> Bool {
            text.runs.contains { $0.link.flatMap(PaperLink.identifier) != nil }
        }
        for (i, block) in blocks.enumerated() {
            let useMarkdown: Bool
            switch block.content {
            case .media: useMarkdown = true
            case .text(let text, _): useMarkdown = hasPaper(text)
            case .table(_, let rows): useMarkdown = rows.contains { $0.contains(where: hasPaper) }
            default: useMarkdown = false
            }
            if useMarkdown {
                flush(i)
                parts.append(Part(id: i, page: nil))
                start = i + 1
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
        var header = false
    }

    struct Layout {
        let frames: [CGRect]
        let height: CGFloat
        /// Column widths of each table, keyed by its block index.
        var columns: [Int: [CGFloat]] = [:]
    }

    let rows: [Row]
    private var layouts = [CGFloat: Layout]()

    init(_ blocks: [ReplyDocument.Block], range: Range<Int>, scale: CGFloat = 1) {
        let body = 14 * scale
        var rows = [Row]()
        for i in range {
            let block = blocks[i]
            let inset = CGFloat(max(0, block.depth - 1)) * 25.2 * scale + (block.quote ? 18 : 0)
            let gap = i == 0 ? 0 : MarkdownReply.spacing(blocks[i-1], block, size: body)
            switch block.content {
            case .text(let value, let level):
                let text = Self.styled(value, level: level, marker: block.marker, scale: scale)
                rows.append(Row(cells: [text], inset: inset, quote: block.quote, gap: gap, table: nil, divider: false))
            case .table(let columns, let data):
                for (index, row) in data.enumerated() {
                    let cells = zip(columns, row).map { col, cell in
                        Self.styled(cell, header: index == 0, alignment: col.alignment, scale: scale)
                    }
                    rows.append(Row(cells: cells, inset: inset, quote: block.quote, gap: index == 0 ? gap : 0,
                                    table: i, divider: index + 1 < data.count, header: index == 0))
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
                    .font: NSFont.systemFont(ofSize: body), .foregroundColor: NSColor(Palette.ink), .paragraphStyle: style,
                ])
                MathFormula.resolve(text, size: body)
                rows.append(Row(cells: [text], inset: inset, quote: block.quote, gap: gap, table: nil, divider: false))
            case .media: preconditionFailure("Media stays in SwiftUI")
            }
        }
        self.rows = rows
    }

    private static func styled(_ text: AttributedString, level: Int = 0, marker: String? = nil,
                               header: Bool = false, alignment: PresentationIntent.TableColumn.Alignment? = nil,
                               scale: CGFloat = 1) -> NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = (alignment == nil ? 5 : 4) * scale
        if alignment == .right { style.alignment = .right }
        if alignment == .center { style.alignment = .center }
        let output = NSMutableAttributedString()
        let size = 14 * scale * MarkdownReply.headingScale(level)
        if let marker {
            style.headIndent = 26 * scale
            style.tabStops = [NSTextTab(textAlignment: .left, location: 26 * scale)]
            output.append(NSAttributedString(string: marker + "\t", attributes: [
                .font: NSFont.systemFont(ofSize: 14 * scale), .foregroundColor: NSColor(Palette.ink), .paragraphStyle: style
            ]))
        }
        for run in text.runs {
            let intent = run.inlinePresentationIntent ?? []
            let weight: NSFont.Weight = intent.contains(.stronglyEmphasized) ? .bold : header || level > 0 ? .semibold : .regular
            var attrs: [NSAttributedString.Key: Any] = [.paragraphStyle: style, .foregroundColor: NSColor(Palette.ink)]
            attrs[.font] = alignment == nil ? NSFont.systemFont(ofSize: size, weight: weight)
                                            : NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
            if intent.contains(.code) {
                attrs[.font] = NSFont.monospacedSystemFont(ofSize: 13 * scale, weight: weight)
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
        var columns = [Int: [CGFloat]]()
        for row in rows {
            if let id = row.table, columns[id] == nil {
                columns[id] = Self.columns(rows.filter { $0.table == id }.map(\.cells), available: max(1, width - row.inset))
            }
        }
        for row in rows {
            y += row.gap
            let available = max(1, width - row.inset)
            let widths = row.table.flatMap { columns[$0] } ?? [available]
            var height = row.code?.height(for: available) ?? 1
            for (cell, cellWidth) in zip(row.cells, widths) {
                let contentWidth = max(1, cellWidth - (row.table != nil ? 20 : 0))
                field.attributedStringValue = cell
                let size = field.cell!.cellSize(forBounds: CGRect(x: 0, y: 0, width: contentWidth, height: 1000000))
                height = max(height, ceil(size.height))
            }
            if row.table != nil { height += 2 * Self.cellPadding + (row.divider ? 1 : 0) }
            frames.append(CGRect(x: row.inset, y: y, width: row.table != nil ? widths.reduce(0, +) : available, height: height))
            y += height
        }
        let layout = Layout(frames: frames, height: y, columns: columns)
        if layouts.count >= 12 { layouts.removeAll(keepingCapacity: true) }
        layouts[width] = layout
        return layout
    }

    /// Space above and below the text of a table row.
    static let cellPadding: CGFloat = 11

    /// A table spans the reading width, like the text around it, so a reply reads as one column.
    /// Each column gets its content width plus an equal share of the spare room; numbers aligned
    /// right then line up at the column's right edge. Long text wraps once the width runs out, and
    /// below the minimum widths the table scrolls horizontally.
    static func columns(_ table: [[NSAttributedString]], available: CGFloat) -> [CGFloat] {
        let count = table.map(\.count).max() ?? 0
        guard count > 0 else { return [] }
        let ideal = (0..<count).map { column -> CGFloat in
            var longest: CGFloat = 48
            for row in table.prefix(48) where column < row.count {
                longest = max(longest, ceil(row[column].size().width) + 30)
                if longest >= 460 { return 460 }
            }
            return longest
        }
        let minimum = ideal.map { min($0, 108) }
        let floor = minimum.reduce(0, +), preferred = ideal.reduce(0, +)
        if available >= preferred {
            let extra = (available - preferred) / CGFloat(count)
            return ideal.map { ($0 + extra).rounded(.down) }
        }
        if available <= floor { return minimum }
        let ratio = (available - floor) / (preferred - floor)
        return zip(minimum, ideal).map { ($0 + ($1 - $0) * ratio).rounded(.down) }
    }
}
