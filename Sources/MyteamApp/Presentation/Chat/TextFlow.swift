import AppKit
import SwiftUI

/// A chain or a single cycle, in source order. Only a whole, unambiguous plain-text
/// fence is eligible. In particular a pipe alone is not evidence of an edge.
struct TextFlow {
    struct Node {
        let title: String
        let detail: String
    }
    struct Link {
        let forward: Bool
        let caption: String
    }
    let nodes: [Node]
    let links: [Link]
    let feedback: String?
    /// A left-to-right chain, laid out in rows, with an optional remark below.
    let wraps: Bool
    let note: String

    /// "A → B → C", possibly continued on further lines. A line only joins the chain when the
    /// break itself carries an arrow, so separate mappings on separate lines stay text.
    private static func chain(_ source: String) -> (nodes: [Node], note: String)? {
        guard source.contains("→"), !source.contains(where: { "│┃|↓↑▼▲⬇⬆←┌└├┬┼┘┐┤┴─━=;{}".contains($0) }) else { return nil }
        var lines = source.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        var note = ""
        if lines.count > 1, let last = lines.last, !last.contains("→"), last.count <= 160,
           let match = last.wholeMatch(of: /[（(](.+)[）)]/) {
            note = String(match.1)
            lines.removeLast()
        }
        guard let first = lines.first, !first.hasPrefix("→"), lines.last?.hasSuffix("→") == false else { return nil }
        for (a, b) in zip(lines, lines.dropFirst()) where a.hasSuffix("→") == b.hasPrefix("→") { return nil }
        let parts = lines.joined(separator: " ").components(separatedBy: "→").map { $0.trimmingCharacters(in: .whitespaces) }
        guard (3...24).contains(parts.count),
              parts.allSatisfy({ $0.count <= 40 && $0.rangeOfCharacter(from: .alphanumerics) != nil }) else { return nil }
        return (parts.map(Self.node), note)
    }

    private static func node(_ part: String) -> Node {
        if let split = part.wholeMatch(of: /([^（(]+)[（(]([^）)]+)[）)]/) {
            return Node(title: String(split.1).trimmingCharacters(in: .whitespaces), detail: String(split.2))
        }
        return Node(title: part, detail: "")
    }

    init?(_ source: String, language: String) {
        guard ["", "text", "txt", "plain", "plaintext", "ascii", "diagram"].contains(language.lowercased()),
              source.utf8.count <= 8192 else { return nil }
        if let chain = Self.chain(source) {
            nodes = chain.nodes
            links = Array(repeating: Link(forward: true, caption: ""), count: chain.nodes.count - 1)
            (feedback, wraps, note) = (nil, true, chain.note)
            return
        }
        (wraps, note) = (false, "")
        guard source.contains(where: { "↓↑▼▲⬇⬆".contains($0) }) else { return nil }
        // A horizontal chain with a single return track below the whole row.
        // Require both corners and the upward arrow; never guess a missing edge.
        if source.contains("→") {
            let lines = source.split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            guard lines.count == 3,
                  lines[1].range(of: #"^[↑▲⬆]\s+[│┃|]$"#, options: .regularExpression) != nil,
                  let match = lines[2].wholeMatch(of: /[└╰][─━-]+\s*([^│┃|↓↑▼▲⬇⬆→←┌└├┬┼┘─━]*?)\s*←?[─━-]*[┘╯]/)
            else { return nil }
            let parts = lines[0].components(separatedBy: "→").map { $0.trimmingCharacters(in: .whitespaces) }
            let back = String(match.1).trimmingCharacters(in: .whitespaces)
            guard (2...4).contains(parts.count), back.count <= 120,
                  parts.allSatisfy({ part in
                      part.count <= 120 && part.rangeOfCharacter(from: .alphanumerics) != nil &&
                      !part.contains(where: { "│┃|↓↑▼▲⬇⬆←┌└├┬┼".contains($0) })
                  }) else { return nil }
            nodes = parts.map(Self.node)
            links = Array(repeating: Link(forward: true, caption: ""), count: nodes.count - 1)
            feedback = back
            return
        }
        feedback = nil
        var nodes = [Node](), links = [Link]()
        var direction: Bool?
        var caption = ""
        var stem = false
        for line in source.split(whereSeparator: \.isNewline) {
            let value = line.trimmingCharacters(in: .whitespaces)
            guard let first = value.first else { continue }
            guard value.count <= 120 else { return nil }
            let arrow = "↓↑▼▲⬇⬆".contains(first)
            if arrow || "│┃|".contains(first) {
                guard !nodes.isEmpty else { return nil }
                if arrow {
                    guard direction == nil else { return nil }
                    direction = "↓▼⬇".contains(first)
                }
                let note = value.dropFirst().trimmingCharacters(in: .whitespaces)
                guard !note.contains(where: { "│┃|↓↑▼▲⬇⬆→←┌└├┬┼".contains($0) }) else { return nil }
                if !note.isEmpty {
                    guard caption.isEmpty else { return nil }
                    caption = note
                }
                stem = true
                continue
            }
            guard nodes.count < 10, !value.contains(where: { "│┃|↓↑▼▲⬇⬆→←┌└├┬┼".contains($0) }),
                  value.rangeOfCharacter(from: .alphanumerics) != nil else { return nil }
            if !nodes.isEmpty {
                guard let direction else { return nil }
                links.append(Link(forward: direction, caption: caption))
            }
            let split = value.firstIndex(of: "：") ?? value.range(of: ": ")?.lowerBound
            if let split, split != value.startIndex, value.index(after: split) != value.endIndex {
                nodes.append(Node(title: String(value[..<split]),
                                  detail: value[value.index(after: split)...].trimmingCharacters(in: .whitespaces)))
            } else {
                nodes.append(Node(title: value, detail: ""))
            }
            direction = nil
            caption = ""
            stem = false
        }
        guard !stem, !links.isEmpty else { return nil }
        self.nodes = nodes
        self.links = links
    }
}

@MainActor extension TextFlow {
    func isConvergence(_ i: Int) -> Bool {
        i > 0 && i < links.count && links[i - 1].forward && !links[i].forward
    }

    /// The exact same measured frames drive SwiftUI sizing, the virtualized
    /// AppKit page and drawing. Narrow replies keep the original vertical axis.
    struct Layout {
        var boxes: [CGRect] = []
        var returnPath: [CGPoint] = []
        /// From the end of one row to the start of the next.
        var turns: [[CGPoint]] = []
        var arrows: [(start: CGPoint, end: CGPoint)] = []
        var labels: [(NSAttributedString, CGRect)] = []
        var height: CGFloat = 0
    }

    private func rows(width: CGFloat) -> Layout {
        let w = min(max(1, width - 32), 1100), gap: CGFloat = 34, drop: CGFloat = 32, inset: CGFloat = 8
        let fit = min(nodes.count, max(1, Int((w + gap) / (108 + gap))))
        // Even rows read better than one full row and a single leftover box.
        let columns = Int((Double(nodes.count) / (Double(nodes.count) / Double(fit)).rounded(.up)).rounded(.up))
        let box = min(190, floor((w - gap * CGFloat(columns - 1)) / CGFloat(columns)))
        let left = ((width - box * CGFloat(columns) - gap * CGFloat(columns - 1)) / 2).rounded()
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        func label(_ value: String, width: CGFloat, font: NSFont, color: NSColor) -> (NSAttributedString, CGFloat) {
            let text = NSAttributedString(string: value, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: style])
            let size = text.boundingRect(with: CGSize(width: max(1, width), height: 10000), options: [.usesLineFragmentOrigin, .usesFontLeading])
            return (text, value.isEmpty ? 0 : ceil(size.height) + 1)
        }
        var result = Layout()
        var y: CGFloat = 4
        for start in stride(from: 0, to: nodes.count, by: columns) {
            let row = nodes[start..<min(start + columns, nodes.count)].map { node in
                (title: label(node.title, width: box - inset * 2, font: .systemFont(ofSize: 14, weight: .semibold), color: NSColor(Palette.ink)),
                 detail: label(node.detail, width: box - inset * 2, font: .systemFont(ofSize: 12), color: NSColor(Palette.fine)))
            }
            let height = max(42, (row.map { $0.title.1 + $0.detail.1 }.max() ?? 0) + 20)
            if let last = result.boxes.last {
                let middle = y - drop / 2, end = left + box / 2
                result.turns.append([CGPoint(x: last.midX, y: last.maxY + 3), CGPoint(x: last.midX, y: middle), CGPoint(x: end, y: middle)])
                result.arrows.append((CGPoint(x: end, y: middle), CGPoint(x: end, y: y - 3)))
            }
            for (i, item) in row.enumerated() {
                let frame = CGRect(x: left + CGFloat(i) * (box + gap), y: y, width: box, height: height)
                if i > 0 { result.arrows.append((CGPoint(x: frame.minX - gap + 5, y: frame.midY), CGPoint(x: frame.minX - 5, y: frame.midY))) }
                result.boxes.append(frame)
                let top = frame.midY - (item.title.1 + item.detail.1) / 2
                result.labels.append((item.title.0, CGRect(x: frame.minX + inset, y: top, width: box - inset * 2, height: item.title.1)))
                if item.detail.1 > 0 {
                    result.labels.append((item.detail.0, CGRect(x: frame.minX + inset, y: top + item.title.1, width: box - inset * 2, height: item.detail.1)))
                }
            }
            result.height = y + height + 14
            y += height + drop
        }
        if !note.isEmpty {
            let (text, height) = label(note, width: w, font: .systemFont(ofSize: 12), color: NSColor(Palette.fine))
            result.labels.append((text, CGRect(x: (width - w) / 2, y: result.height - 2, width: w, height: height)))
            result.height += height + 10
        }
        return result
    }

    func layout(width: CGFloat) -> Layout {
        if wraps { return rows(width: width) }
        let w = min(max(1, width - 32), 1100)
        let cycle = feedback != nil
        let spacing: CGFloat = cycle ? 28 : (links.allSatisfy { $0.caption.isEmpty } ? 52 : 138)
        let horizontal = w >= CGFloat(nodes.count) * (cycle ? 68 : 156) + CGFloat(links.count) * spacing
        let style = NSMutableParagraphStyle()
        style.alignment = horizontal ? .center : .left
        style.lineBreakMode = .byWordWrapping
        func label(_ value: String, width: CGFloat, font: NSFont, color: NSColor) -> (NSAttributedString, CGFloat) {
            let text = NSAttributedString(string: value, attributes: [
                .font: font, .foregroundColor: color, .paragraphStyle: style
            ])
            let size = text.boundingRect(with: CGSize(width: max(1, width), height: 10000),
                                         options: [.usesLineFragmentOrigin, .usesFontLeading])
            return (text, value.isEmpty ? 0 : ceil(size.height) + 1)
        }
        let count = CGFloat(nodes.count)
        let boxWidth = horizontal ? min(200, floor(w / (count + CGFloat(links.count) * (cycle ? 0.42 : 0.88)))) : min(w, 460)
        let gap = horizontal ? (w - boxWidth * count) / CGFloat(links.count) : 0
        let inset: CGFloat = horizontal ? (cycle ? 5 : 10) : 24
        let textWidth = max(1, boxWidth - inset * 2)
        let titles = nodes.map { label($0.title, width: textWidth, font: .systemFont(ofSize: 15, weight: .semibold), color: NSColor(Palette.ink)) }
        let details = nodes.map { label($0.detail, width: textWidth, font: .systemFont(ofSize: 13), color: NSColor(Palette.fine)) }
        let noteWidth = max(1, horizontal ? gap - 14 : boxWidth - 60)
        let notes = links.map { label($0.caption, width: noteWidth, font: .systemFont(ofSize: 12, weight: .medium), color: NSColor(Palette.fine)) }
        let heights = nodes.indices.map { titles[$0].1 + details[$0].1 + (details[$0].1 > 0 ? 5 : 0) }
        let noteHeight = notes.map { $0.1 }.max() ?? 0
        let rowHeight = max((heights.max() ?? 0) + 30, noteHeight + 34, 58)
        var result = Layout()
        var x = ((width - (horizontal ? w : boxWidth)) / 2).rounded()
        var y: CGFloat = 4
        for i in nodes.indices {
            let box = CGRect(x: x, y: y, width: boxWidth, height: horizontal ? rowHeight : heights[i] + 22)
            result.boxes.append(box)
            let top = box.midY - heights[i] / 2
            result.labels.append((titles[i].0, CGRect(x: x + inset, y: top, width: textWidth, height: titles[i].1)))
            if details[i].1 > 0 {
                result.labels.append((details[i].0, CGRect(x: x + inset, y: top + titles[i].1 + 5, width: textWidth, height: details[i].1)))
            }
            result.height = box.maxY + 14
            guard i < links.count else { break }
            let (text, h) = notes[i]
            var start: CGPoint, end: CGPoint
            let note: CGRect
            if horizontal {
                x = box.maxX + gap
                let line = box.midY + (noteHeight > 0 ? noteHeight / 2 + 4 : 0)
                start = CGPoint(x: box.maxX + 5, y: line)
                end = CGPoint(x: x - 5, y: line)
                note = CGRect(x: box.maxX + 7, y: line - h - 8, width: noteWidth, height: h)
            } else {
                y = box.maxY + max(30, h + 16)
                start = CGPoint(x: box.minX + 25, y: box.maxY + 3)
                end = CGPoint(x: start.x, y: y - 3)
                note = CGRect(x: start.x + 14, y: (y + box.maxY - h) / 2, width: noteWidth, height: h)
            }
            if h > 0 { result.labels.append((text, note)) }
            result.arrows.append(links[i].forward ? (start, end) : (end, start))
        }
        if let feedback, let first = result.boxes.first, let last = result.boxes.last {
            let left = horizontal ? first.midX : first.minX - 11
            let right = horizontal ? last.midX : last.midX
            let span = max(1, right - left - 14)
            let (text, h) = label(feedback, width: span, font: .systemFont(ofSize: 12, weight: .medium), color: NSColor(Palette.fine))
            let baseline = last.maxY + (h > 0 ? h + 17 : 22)
            result.returnPath = [CGPoint(x: right, y: last.maxY + 3), CGPoint(x: right, y: baseline),
                                 CGPoint(x: left, y: baseline)]
            if horizontal {
                result.arrows.append((CGPoint(x: left, y: baseline), CGPoint(x: left, y: first.maxY + 4)))
            } else {
                result.returnPath.append(CGPoint(x: left, y: first.midY))
                result.arrows.append((CGPoint(x: left, y: first.midY), CGPoint(x: first.minX - 2, y: first.midY)))
            }
            if h > 0 { result.labels.append((text, CGRect(x: left + 7, y: last.maxY + 10, width: span, height: h))) }
            result.height = baseline + 15
        }
        return result
    }
}

final class TextFlowCanvas: NSView {
    let flow: TextFlow
    override var isFlipped: Bool { true }

    init(_ flow: TextFlow, source: String) {
        self.flow = flow
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(source)
    }
    required init?(coder: NSCoder) { nil }

    override func draw(_ dirtyRect: NSRect) {
        let layout = flow.layout(width: bounds.width)
        // A single accent traces the connections. Text stays high-contrast.
        let accent = NSColor(srgbRed: 0.85, green: 0.467, blue: 0.341, alpha: 1)
        for (i, box) in layout.boxes.enumerated() {
            let focus = flow.isConvergence(i)
            let path = NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10)
            (focus ? accent.withAlphaComponent(0.10) : NSColor.white.withAlphaComponent(0.72)).setFill()
            path.fill()
            (focus ? accent : NSColor(Palette.ink.opacity(0.22))).setStroke()
            path.lineWidth = focus ? 1.5 : 1
            path.stroke()
        }
        for route in [layout.returnPath] + layout.turns {
            guard let start = route.first else { continue }
            let bend = NSBezierPath()
            bend.move(to: start)
            for point in route.dropFirst() { bend.line(to: point) }
            bend.lineJoinStyle = .round
            bend.lineWidth = 1.7
            accent.setStroke()
            bend.stroke()
        }
        for (a, b) in layout.arrows {
            let angle = atan2(b.y - a.y, b.x - a.x)
            let line = NSBezierPath()
            line.move(to: a)
            line.line(to: b)
            for delta in [-CGFloat.pi / 6, CGFloat.pi / 6] {
                line.move(to: b)
                line.line(to: CGPoint(x: b.x - 8 * cos(angle + delta), y: b.y - 8 * sin(angle + delta)))
            }
            accent.setStroke()
            line.lineCapStyle = .round
            line.lineWidth = 1.7
            line.stroke()
        }
        for (text, rect) in layout.labels {
            text.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading])
        }
    }
}
