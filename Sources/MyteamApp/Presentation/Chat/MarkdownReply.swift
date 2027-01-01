import SwiftUI
import MyteamCore

struct MarkdownReply: View, Equatable {
    let source: String
    let directory: String?
    let report: Bool
    /// Parsing and laying out a long reply is the expensive part of the chat, so an unchanged one is left alone.
    nonisolated static func == (a: Self, b: Self) -> Bool { a.source == b.source && a.directory == b.directory && a.report == b.report }
    init(_ source: String, directory: String? = nil, report: Bool = false) {
        self.report = report
        self.source = source
        self.directory = directory
    }
    var blocks: [ReplyDocument.Block] { ReplyDocument.parse(source).blocks }
    /// Below this a report is laid out in full. A lazy stack guesses the height of rows it has not
    /// built; tables and charts change height once they measure themselves, so a report scrolled to
    /// the middle kept correcting its offset, building and dropping rows forever (the 文献 page froze).
    /// Real readings stay under about 80 blocks; only very long reports pay for laziness.
    static let lazyBlocks = 100
    @Environment(\.textScale) private var textScale
    private var bodySize: CGFloat { (report ? 16 : 14) * textScale }

    static func spacing(_ previous: ReplyDocument.Block, _ current: ReplyDocument.Block, size bodySize: CGFloat) -> CGFloat {
        if case .rule = current.content { return bodySize * 1.5 }
        if case .rule = previous.content { return bodySize * 1.5 }
        // A heading opens a section, so it keeps more room above than a paragraph; what follows hugs it.
        if case .text(_, let level) = current.content, level > 0 { return bodySize * 1.7 }
        if current.depth > 0 && previous.depth > 0 { return 6 }
        if current.quote && previous.quote { return 6 }
        if case .text(_, let level) = previous.content, level > 0 { return 6 }
        if current.depth > 0 { return 8 }
        return bodySize * 1.3
    }

    private func textFont(_ level: Int) -> Font {
        .system(size: bodySize * Self.headingScale(level), weight: level == 0 ? .regular : .semibold)
    }

    static func headingScale(_ level: Int) -> CGFloat {
        switch level {
        case 1: 1.5
        case 2: 1.25
        case 3: 1.125
        default: 1
        }
    }

    @ViewBuilder
    func blockView(_ blocks: [ReplyDocument.Block], _ i: Int, charts: [Int:[ReportSeries]] = [:]) -> some View {
        let block = blocks[i]
        HStack(alignment:.firstTextBaseline, spacing:6) {
            if block.depth > 0 {
                Text(block.marker == "•" && block.depth > 1 ? (block.depth == 2 ? "◦" : "▪") : block.marker ?? "")
                    .font(.system(size: bodySize, weight: .medium)).monospacedDigit()
                    .fixedSize().frame(minWidth: bodySize * 1.4, alignment: .trailing)
            }
            switch block.content {
            case .media(let url, let alt):
                Group {
                    if ChatMovie.extensions.contains(url.pathExtension.lowercased()) {
                        ReplyMovie(source: .project(url, directory), title: alt.isEmpty ? url.lastPathComponent : alt, report: report)
                    } else {
                        ReplyPicture(url: url, directory: directory, alt: alt, report: report)
                    }
                }.id([directory ?? "", url.absoluteString])
            case .text(let value, let level) where level == 0 && PaperLinkLine.code(value) != nil:
                PaperLinkSlot(code: PaperLinkLine.code(value)!) {
                    MathFormula.text(value, size: bodySize).font(textFont(0)).lineSpacing(bodySize * 0.36)
                        .fixedSize(horizontal:false, vertical:true)
                }
            case .text(let value, let level):
                MathFormula.text(value, size: bodySize * Self.headingScale(level)).font(textFont(level)).lineSpacing(bodySize * 0.36)
                    .fixedSize(horizontal:false, vertical:true)
            case .code(let code): CodeBlock(code: code.panel).id([code.language, code.source])
            case .math(let token):
                if let entry = MathFormula.entry(token) {
                    let image = MathFormula.render(entry, size: bodySize).image
                    // Centred like a typeset equation; a wide one scrolls instead of shrinking.
                    ViewThatFits(in: .horizontal) {
                        Image(nsImage: image).frame(maxWidth: .infinity)
                        ScrollView(.horizontal) { Image(nsImage: image) }
                    }.accessibilityLabel(Text(verbatim: entry.tex))
                }
            case .rule: Palette.ink.opacity(0.16).frame(height: 1)
            case .table(let columns, let rows):
                VStack(alignment:.leading,spacing:12) {
                    ReplyTable(columns:columns,rows:rows,report:report)
                    if let series = charts[i] {
                        ReportPlot(series:series)
                    }
                }
            }
        }
        .padding(.leading,CGFloat(max(0,block.depth-1))*bodySize*1.8 + (block.quote ? 18 : 0))
        .overlay(alignment:.leading) {
            if block.quote { Capsule().fill(Palette.ink.opacity(0.2)).frame(width:3) }
        }
        .padding(.top, i == 0 ? 0 : Self.spacing(blocks[i-1], block, size: bodySize))
    }

    var body: some View {
        let document = ReplyDocument.parse(source)
        let blocks = document.blocks
        let charts = report ? document.reportCharts : [:]
        let content = ForEach(blocks.indices, id:\.self) { i in blockView(blocks, i, charts:charts) }
        Group {
            if report && blocks.count > Self.lazyBlocks {
                LazyVStack(alignment:.leading,spacing:0) { content }
                    .frame(maxWidth:840,alignment:.leading)
                    .padding(.horizontal,12).padding(.vertical,10)
            } else if report {
                VStack(alignment:.leading,spacing:0) { content }
                    .frame(maxWidth:840,alignment:.leading)
                    .padding(.horizontal,12).padding(.vertical,10)
            } else {
                VStack(alignment:.leading,spacing:0) { content }
            }
        }.tint(Palette.blue)
            .frame(maxWidth:.infinity, alignment:report ? .center : .leading).textSelection(.enabled)
    }
}

struct ReplyTable: View {
    @Environment(\.textScale) private var textScale
    let columns: [ReplyDocument.Column]
    let rows: [[AttributedString]]
    var report = false
    @State private var width: CGFloat = 0

    private func alignment(_ column: ReplyDocument.Column) -> Alignment {
        switch column.alignment {
        case .center: .center
        case .right: .trailing
        default: .leading
        }
    }

    /// The table spans the reading width like the text around it. Each column gets its content
    /// width plus an equal share of the spare room, so right-aligned numbers line up at their
    /// column's edge. Long prose wraps once the width runs out, and the table scrolls horizontally
    /// only when even the minimum column widths cannot fit.
    static func sizes(_ rows: [[AttributedString]], available: CGFloat, fontSize: CGFloat) -> [CGFloat] {
        guard let header = rows.first, !header.isEmpty else { return [] }
        let font = NSFont.monospacedDigitSystemFont(ofSize:fontSize,weight:.medium)
        let ideal = header.indices.map { column -> CGFloat in
            var longest: CGFloat = 64
            for row in rows.prefix(48) where column < row.count {
                let text = String(row[column].characters.prefix(240)) as NSString
                longest = max(longest,ceil(text.size(withAttributes:[.font:font]).width) + 24)
                if longest >= 4_000 { return 4_000 }
            }
            return longest
        }
        let minimum = ideal.map { min($0,126) }
        let floorWidth = minimum.reduce(0,+)
        let preferred = ideal.reduce(0,+)
        if available <= floorWidth { return minimum }
        if available >= preferred {
            let extra = (available - preferred) / CGFloat(ideal.count)
            return ideal.map { $0 + extra }
        }
        // Short columns keep their full width; long ones give up room in proportion to their excess.
        let ratio = (available - floorWidth) / (preferred - floorWidth)
        return zip(minimum,ideal).map { $0 + ($1 - $0) * ratio }
    }

    var body: some View {
        let size: CGFloat = (report ? 15 : 14) * textScale
        let sizes = Self.sizes(rows,available:width,fontSize:size)
        ScrollView(.horizontal) {
            VStack(spacing:0) {
                ForEach(rows.indices, id:\.self) { row in
                    HStack(alignment:.top,spacing:0) {
                        ForEach(columns.indices, id:\.self) { col in
                            let align = alignment(columns[col])
                            MathFormula.text(rows[row][col], size: size)
                                .font(.system(size:size,weight:row == 0 ? .semibold : .regular))
                                .lineSpacing(4).monospacedDigit()
                                .multilineTextAlignment(align == .trailing ? .trailing : align == .center ? .center : .leading)
                                .fixedSize(horizontal:false,vertical:true)
                                .padding(.horizontal,10).padding(.vertical,report ? 12 : 11)
                                .frame(width:sizes[col],alignment:align)
                        }
                    }
                    if row+1 < rows.count {
                        Palette.ink.opacity(row == 0 ? 0.3 : 0.12).frame(height:1)
                    }
                }
            }.frame(width:sizes.reduce(0,+))
                .frame(minWidth:width,alignment:.leading)
        }
        .onGeometryChange(for:CGFloat.self) { $0.size.width } action: { width = $0 }
    }
}
