import AppKit

/// A small, synchronous layout for Mermaid `graph` and `flowchart` blocks.
/// Anything else, or anything it cannot read, stays as source text.
@MainActor struct MermaidGraph {
    enum Shape { case box, round, stadium, diamond, circle, hexagon, database }
    struct Node {
        let id: String
        var label: String
        var shape: Shape
        var frame = CGRect.zero
    }
    struct Edge {
        let from: Int
        let to: Int
        let label: String
        let arrow: Bool
        let dashed: Bool
        let thick: Bool
    }

    private(set) var nodes: [Node] = []
    private(set) var edges: [Edge] = []
    let horizontal: Bool
    private(set) var size = CGSize.zero
    static let font = NSFont.systemFont(ofSize: 12.5)
    static let labelFont = NSFont.systemFont(ofSize: 11)

    init?(_ source: String) {
        var lines = source.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && !$0.hasPrefix("%%") }
        guard let header = lines.first?.split(separator: " ", maxSplits: 2), let kind = header.first,
              ["graph", "flowchart"].contains(kind.lowercased()) else { return nil }
        let direction = header.count > 1 ? header[1].uppercased().trimmingCharacters(in: CharacterSet(charactersIn: ";")) : "TD"
        horizontal = direction == "LR" || direction == "RL"
        lines.removeFirst()
        if header.count > 2 { lines.insert(String(header[2]), at: 0) }
        var index = [String: Int]()
        for line in lines.flatMap({ $0.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) } }) {
            let word = line.split(separator: " ").first.map(String.init) ?? ""
            if ["subgraph", "end", "classDef", "class", "style", "linkStyle", "click", "direction"].contains(word) { continue }
            guard Self.statement(line, nodes: &nodes, edges: &edges, index: &index) else { return nil }
        }
        guard !nodes.isEmpty, nodes.count <= 80, edges.count <= 160 else { return nil }
        layout()
    }

    // MARK: Parsing

    private static func statement(_ line: String, nodes: inout [Node], edges: inout [Edge], index: inout [String: Int]) -> Bool {
        var scanner = Substring(line)
        var previous: [Int] = []
        var pending: (label: String, arrow: Bool, dashed: Bool, thick: Bool)?
        while !scanner.isEmpty {
            scanner = scanner.drop(while: \.isWhitespace)
            // One or more nodes joined by &.
            var group: [Int] = []
            repeat {
                scanner = scanner.drop(while: { $0.isWhitespace || $0 == "&" })
                guard let node = Self.node(&scanner) else { return false }
                if let i = index[node.id] {
                    if node.label != node.id || node.shape != .box { nodes[i].label = node.label; nodes[i].shape = node.shape }
                    group.append(i)
                } else {
                    index[node.id] = nodes.count
                    group.append(nodes.count)
                    nodes.append(node)
                }
                scanner = scanner.drop(while: \.isWhitespace)
            } while scanner.first == "&"
            if let edge = pending {
                for from in previous { for to in group {
                    edges.append(Edge(from: from, to: to, label: edge.label, arrow: edge.arrow, dashed: edge.dashed, thick: edge.thick))
                } }
            }
            previous = group
            scanner = scanner.drop(while: \.isWhitespace)
            if scanner.isEmpty { break }
            guard let edge = Self.edge(&scanner) else { return false }
            pending = edge
        }
        return true
    }

    private static func node(_ s: inout Substring) -> Node? {
        let id = s.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }
        guard !id.isEmpty else { return nil }
        s = s.dropFirst(id.count)
        let shapes: [(String, String, Shape)] = [
            ("([", "])", .stadium), ("[[", "]]", .box), ("[(", ")]", .database), ("((", "))", .circle),
            ("{{", "}}", .hexagon), ("[", "]", .box), ("(", ")", .round), ("{", "}", .diamond), (">", "]", .box),
        ]
        for (open, close, shape) in shapes where s.hasPrefix(open) {
            let rest = s.dropFirst(open.count)
            guard let end = rest.range(of: close) else { return nil }
            s = rest[end.upperBound...]
            return Node(id: String(id), label: Self.clean(rest[..<end.lowerBound]), shape: shape)
        }
        return Node(id: String(id), label: String(id), shape: .box)
    }

    private static func clean(_ text: Substring) -> String {
        var value = text.trimmingCharacters(in: .whitespaces)
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
        for br in ["<br/>", "<br />", "<br>"] { value = value.replacingOccurrences(of: br, with: "\n") }
        return value
    }

    private static func edge(_ s: inout Substring) -> (label: String, arrow: Bool, dashed: Bool, thick: Bool)? {
        let body = Array(s.prefix { "-=.<>ox".contains($0) })
        // `o` and `x` end an arrow only when a space follows; otherwise they start the next id.
        var count = body.count
        while count > 0, "ox".contains(body[count - 1]) {
            let after = s.dropFirst(count).first
            if count >= 3, after == nil || after!.isWhitespace { break }
            count -= 1
        }
        let token = String(body.prefix(count))
        guard token.count >= 2, token.contains(where: { "-=".contains($0) }) else { return nil }
        s = s.dropFirst(token.count)
        var label = ""
        var arrow = token.hasSuffix(">") || token.hasSuffix("o") || token.hasSuffix("x")
        let dashed = token.contains(".")
        let thick = token.contains("=")
        if ["--", "==", "-."].contains(token), let closing = ["-->", "==>", "-.->", "---", "===", "-.-"].compactMap({ s.range(of: $0) }).min(by: { $0.lowerBound < $1.lowerBound }) {
            // `A -- text --> B`
            let text = s[..<closing.lowerBound]
            if !text.contains("[") && !text.contains("(") {
                label = clean(text)
                arrow = s[closing].hasSuffix(">")
                s = s[closing.upperBound...]
            }
        }
        s = s.drop(while: \.isWhitespace)
        if s.first == "|", let end = s.dropFirst().firstIndex(of: "|") {
            label = clean(s[s.index(after: s.startIndex)..<end])
            s = s[s.index(after: end)...]
        }
        return (label, arrow, dashed, thick)
    }

    // MARK: Layout

    private static func measure(_ text: String, font: NSFont) -> CGSize {
        let rect = (text as NSString).boundingRect(with: CGSize(width: 220, height: 1000), options: [.usesLineFragmentOrigin], attributes: [.font: font])
        return CGSize(width: ceil(rect.width), height: ceil(rect.height))
    }

    private mutating func layout() {
        // Longest path from the sources, ignoring edges that close a cycle.
        var rank = Array(repeating: 0, count: nodes.count)
        var state = Array(repeating: 0, count: nodes.count)
        var forward = Array(repeating: [Int](), count: nodes.count)
        var order = [Int]()
        func visit(_ n: Int) {
            state[n] = 1
            for edge in edges where edge.from == n {
                if state[edge.to] == 0 { visit(edge.to) }
                if state[edge.to] == 2 || state[edge.to] == 0 { forward[n].append(edge.to) }
            }
            state[n] = 2
            order.append(n)
        }
        for n in nodes.indices where state[n] == 0 { visit(n) }
        for n in order.reversed() { for m in forward[n] { rank[m] = max(rank[m], rank[n] + 1) } }
        let layers = (0...(rank.max() ?? 0)).map { r in nodes.indices.filter { rank[$0] == r } }

        let sizes = nodes.map { node -> CGSize in
            let text = Self.measure(node.label, font: Self.font)
            var size = CGSize(width: max(64, text.width + 24), height: max(32, text.height + 14))
            if node.shape == .diamond { size = CGSize(width: size.width * 1.4, height: size.height * 1.5) }
            if node.shape == .circle { let d = max(size.width, size.height); size = CGSize(width: d, height: d) }
            return size
        }
        let gap: CGFloat = 26
        let step: CGFloat = horizontal ? 64 : 46
        // Breadth of a layer runs across the flow; depth runs along it.
        func breadth(_ s: CGSize) -> CGFloat { horizontal ? s.height : s.width }
        func depth(_ s: CGSize) -> CGFloat { horizontal ? s.width : s.height }
        let spans = layers.map { layer in layer.map { breadth(sizes[$0]) }.reduce(0, +) + CGFloat(max(0, layer.count - 1)) * gap }
        let widest = spans.max() ?? 0
        var along: CGFloat = 8
        for (l, layer) in layers.enumerated() {
            let thickness = layer.map { depth(sizes[$0]) }.max() ?? 0
            var across = 8 + (widest - spans[l]) / 2
            for n in layer {
                let s = sizes[n]
                let origin = horizontal
                    ? CGPoint(x: along + (thickness - s.width) / 2, y: across)
                    : CGPoint(x: across, y: along + (thickness - s.height) / 2)
                nodes[n].frame = CGRect(origin: origin, size: s)
                across += breadth(s) + gap
            }
            along += thickness + step
        }
        let bounds = nodes.reduce(CGRect.null) { $0.union($1.frame) }
        size = CGSize(width: ceil(bounds.maxX + 8), height: ceil(bounds.maxY + 8))
    }
}

/// Draws a laid-out graph. Text stays crisp at any scale.
final class MermaidCanvas: NSView {
    override var isFlipped: Bool { true }
    let graph: MermaidGraph
    init(_ graph: MermaidGraph) {
        self.graph = graph
        super.init(frame: CGRect(origin: .zero, size: graph.size))
    }
    required init?(coder: NSCoder) { nil }

    private func point(on rect: CGRect, toward target: CGPoint) -> CGPoint {
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let dx = target.x - c.x, dy = target.y - c.y
        guard dx != 0 || dy != 0 else { return c }
        let scale = min(abs(dx) > 0 ? rect.width / 2 / abs(dx) : .infinity, abs(dy) > 0 ? rect.height / 2 / abs(dy) : .infinity)
        return CGPoint(x: c.x + dx * scale, y: c.y + dy * scale)
    }

    override func draw(_ dirtyRect: NSRect) {
        let offset = CGPoint(x: 14, y: 0)
        let ink = NSColor(Palette.ink)
        let line = ink.withAlphaComponent(0.55)
        let fill = NSColor(Palette.blue).withAlphaComponent(0.09)
        let stroke = NSColor(Palette.blue).withAlphaComponent(0.55)
        func shifted(_ r: CGRect) -> CGRect { r.offsetBy(dx: offset.x, dy: offset.y) }

        for edge in graph.edges {
            let a = shifted(graph.nodes[edge.from].frame), b = shifted(graph.nodes[edge.to].frame)
            let path = NSBezierPath()
            path.lineWidth = edge.thick ? 2 : 1.2
            if edge.dashed { path.setLineDash([4, 3], count: 2, phase: 0) }
            let start: CGPoint, end: CGPoint
            if edge.from == edge.to {
                start = CGPoint(x: a.maxX, y: a.midY - 6); end = CGPoint(x: a.maxX, y: a.midY + 6)
                path.move(to: start)
                path.curve(to: end, controlPoint1: CGPoint(x: a.maxX + 30, y: a.midY - 22), controlPoint2: CGPoint(x: a.maxX + 30, y: a.midY + 22))
            } else {
                start = point(on: a, toward: CGPoint(x: b.midX, y: b.midY))
                end = point(on: b, toward: CGPoint(x: a.midX, y: a.midY))
                path.move(to: start)
                path.line(to: end)
            }
            line.setStroke()
            path.stroke()
            if edge.arrow {
                let angle = atan2(end.y - start.y, end.x - start.x)
                let head = NSBezierPath()
                head.move(to: end)
                head.line(to: CGPoint(x: end.x - 8 * cos(angle - 0.42), y: end.y - 8 * sin(angle - 0.42)))
                head.line(to: CGPoint(x: end.x - 8 * cos(angle + 0.42), y: end.y - 8 * sin(angle + 0.42)))
                head.close()
                line.setFill()
                head.fill()
            }
            if !edge.label.isEmpty {
                let attributes: [NSAttributedString.Key: Any] = [.font: MermaidGraph.labelFont, .foregroundColor: ink.withAlphaComponent(0.8)]
                let text = edge.label as NSString
                let size = text.size(withAttributes: attributes)
                let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                let box = CGRect(x: mid.x - size.width / 2 - 4, y: mid.y - size.height / 2 - 1, width: size.width + 8, height: size.height + 2)
                NSColor(Palette.page).setFill()
                NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
                text.draw(at: CGPoint(x: box.minX + 4, y: box.minY + 1), withAttributes: attributes)
            }
        }

        let style = NSMutableParagraphStyle()
        style.alignment = .center
        let attributes: [NSAttributedString.Key: Any] = [.font: MermaidGraph.font, .foregroundColor: ink, .paragraphStyle: style]
        for node in graph.nodes {
            let r = shifted(node.frame)
            let path: NSBezierPath
            switch node.shape {
            case .box: path = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
            case .round: path = NSBezierPath(roundedRect: r, xRadius: 10, yRadius: 10)
            case .stadium: path = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
            case .circle: path = NSBezierPath(ovalIn: r)
            case .database: path = NSBezierPath(roundedRect: r, xRadius: 12, yRadius: 6)
            case .diamond, .hexagon:
                path = NSBezierPath()
                let inset = node.shape == .diamond ? r.width / 2 : 12
                path.move(to: CGPoint(x: r.minX, y: r.midY))
                path.line(to: CGPoint(x: r.minX + inset, y: r.minY))
                if node.shape == .hexagon { path.line(to: CGPoint(x: r.maxX - inset, y: r.minY)) }
                path.line(to: CGPoint(x: r.maxX, y: r.midY))
                path.line(to: CGPoint(x: r.maxX - inset, y: r.maxY))
                if node.shape == .hexagon { path.line(to: CGPoint(x: r.minX + inset, y: r.maxY)) }
                path.line(to: CGPoint(x: r.minX + inset, y: r.maxY))
                path.close()
            }
            NSColor(Palette.page).setFill(); path.fill()
            fill.setFill(); path.fill()
            stroke.setStroke(); path.lineWidth = 1; path.stroke()
            let text = node.label as NSString
            let bounds = text.boundingRect(with: CGSize(width: 220, height: 1000), options: [.usesLineFragmentOrigin], attributes: attributes)
            text.draw(with: CGRect(x: r.midX - 110, y: r.midY - ceil(bounds.height) / 2, width: 220, height: ceil(bounds.height) + 2),
                      options: [.usesLineFragmentOrigin], attributes: attributes)
        }
    }
}
