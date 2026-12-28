import AppKit

/// A small, synchronous layered layout for Mermaid `graph` and `flowchart` blocks:
/// cycles are broken so that sources stay on top, long edges are routed through
/// their own lanes instead of across boxes, layers are reordered to cut crossings,
/// nodes are placed so that chains run straight, and subgraphs get a titled frame.
/// Anything else, or anything it cannot read, stays as source text.
@MainActor struct MermaidGraph {
    enum Shape { case box, round, stadium, diamond, circle, hexagon, database }
    struct Node {
        let id: String
        var label: String
        var shape: Shape
        var cluster: Int? = nil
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
    struct Cluster {
        let id: String
        let title: String
        let parent: Int?
        var frame = CGRect.null
    }
    /// One stretch of an edge: a straight line, or a curve with two control points.
    struct Piece {
        var a: CGPoint
        var b: CGPoint
        var c1: CGPoint?
        var c2: CGPoint?
        func reversed() -> Piece { Piece(a: b, b: a, c1: c2, c2: c1) }
        func moved(_ f: (CGPoint) -> CGPoint) -> Piece { Piece(a: f(a), b: f(b), c1: c1.map(f), c2: c2.map(f)) }
    }
    struct Route {
        var pieces: [Piece]
        var label: CGPoint
        var end: CGPoint { pieces.last?.b ?? .zero }
        /// Where the last stretch comes from, for the arrow head.
        var approach: CGPoint { pieces.last.map { $0.c2 ?? $0.a } ?? .zero }
    }

    private(set) var nodes: [Node] = []
    private(set) var edges: [Edge] = []
    private(set) var clusters: [Cluster] = []
    private(set) var routes: [Route] = []
    let horizontal: Bool
    private(set) var size = CGSize.zero
    static let font = NSFont.systemFont(ofSize: 12.5)
    static let labelFont = NSFont.systemFont(ofSize: 11)
    static let titleFont = NSFont.systemFont(ofSize: 11, weight: .semibold)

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
        var open: [Int] = []
        for line in lines.flatMap({ $0.split(separator: ";").map { $0.trimmingCharacters(in: .whitespaces) } }) {
            let word = line.split(separator: " ").first.map(String.init) ?? ""
            if word == "subgraph" {
                clusters.append(Self.cluster(String(line.dropFirst(word.count)), parent: open.last))
                open.append(clusters.count - 1)
                continue
            }
            if word == "end" { _ = open.popLast(); continue }
            if ["classDef", "class", "style", "linkStyle", "click", "direction"].contains(word) { continue }
            guard Self.statement(line, cluster: open.last, nodes: &nodes, edges: &edges, index: &index) else { return nil }
        }
        guard !nodes.isEmpty, nodes.count <= 80, edges.count <= 160 else { return nil }
        layout()
    }

    // MARK: Parsing

    private static func cluster(_ text: String, parent: Int?) -> Cluster {
        let rest = text.trimmingCharacters(in: .whitespaces)
        var s = Substring(rest)
        let id = s.prefix { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-" }
        s = s.dropFirst(id.count).drop(while: \.isWhitespace)
        if !id.isEmpty, s.first == "[", let close = s.lastIndex(of: "]") {
            return Cluster(id: String(id), title: clean(s[s.index(after: s.startIndex)..<close]), parent: parent)
        }
        let title = clean(Substring(rest))
        return Cluster(id: id.isEmpty ? title : String(id), title: title, parent: parent)
    }

    private static func statement(_ line: String, cluster: Int?, nodes: inout [Node], edges: inout [Edge], index: inout [String: Int]) -> Bool {
        var scanner = Substring(line)
        var previous: [Int] = []
        var pending: (label: String, arrow: Bool, dashed: Bool, thick: Bool)?
        while !scanner.isEmpty {
            scanner = scanner.drop(while: \.isWhitespace)
            // One or more nodes joined by &.
            var group: [Int] = []
            repeat {
                scanner = scanner.drop(while: { $0.isWhitespace || $0 == "&" })
                guard var node = Self.node(&scanner) else { return false }
                if let i = index[node.id] {
                    if node.label != node.id || node.shape != .box { nodes[i].label = node.label; nodes[i].shape = node.shape }
                    group.append(i)
                } else {
                    node.cluster = cluster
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

    static func measure(_ text: String, font: NSFont) -> CGSize {
        let rect = (text as NSString).boundingRect(with: CGSize(width: 220, height: 1000), options: [.usesLineFragmentOrigin], attributes: [.font: font])
        return CGSize(width: ceil(rect.width), height: ceil(rect.height))
    }

    /// The top-level subgraph a cluster belongs to.
    private func outermost(_ cluster: Int?) -> Int? {
        var c = cluster
        while let current = c, let parent = clusters[current].parent { c = parent }
        return c
    }

    private func inside(_ node: Int, _ cluster: Int) -> Bool {
        var c = nodes[node].cluster
        while let current = c { if current == cluster { return true }; c = clusters[current].parent }
        return false
    }

    private mutating func layout() {
        let n = nodes.count
        let sizes = nodes.map { node -> CGSize in
            let text = Self.measure(node.label, font: Self.font)
            var size = CGSize(width: max(64, text.width + 24), height: max(32, text.height + 14))
            if node.shape == .diamond { size = CGSize(width: size.width * 1.4, height: size.height * 1.5) }
            if node.shape == .circle { let d = max(size.width, size.height); size = CGSize(width: d, height: d) }
            return size
        }
        // Breadth runs across the flow, depth along it. Layout works top-down and turns at the end.
        func breadth(_ s: CGSize) -> CGFloat { horizontal ? s.height : s.width }
        func depth(_ s: CGSize) -> CGFloat { horizontal ? s.width : s.height }

        // 1. Break cycles (Eades–Lin–Smyth): sources first, sinks last, then the most outgoing.
        let links = edges.indices.filter { edges[$0].from != edges[$0].to }
        var alive = Set(0..<n)
        var head: [Int] = [], tail: [Int] = []
        func degree(_ v: Int) -> (into: Int, out: Int) {
            var into = 0, out = 0
            for e in links {
                let a = edges[e].from, b = edges[e].to
                guard alive.contains(a), alive.contains(b) else { continue }
                if a == v { out += 1 }
                if b == v { into += 1 }
            }
            return (into, out)
        }
        while !alive.isEmpty {
            var changed = true
            while changed {
                changed = false
                for v in alive.sorted() where degree(v).out == 0 { tail.insert(v, at: 0); alive.remove(v); changed = true }
                for v in alive.sorted() where degree(v).into == 0 { head.append(v); alive.remove(v); changed = true }
            }
            if let v = alive.sorted().max(by: { a, b in
                let x = degree(a), y = degree(b)
                return (x.out - x.into, -a) < (y.out - y.into, -b)
            }) { head.append(v); alive.remove(v) }
        }
        let sequence = head + tail
        var position = Array(repeating: 0, count: n)
        for (i, v) in sequence.enumerated() { position[v] = i }
        let oriented: [(a: Int, b: Int, reversed: Bool)] = edges.map { e in
            position[e.from] <= position[e.to] ? (e.from, e.to, false) : (e.to, e.from, true)
        }

        // 2. Layers: longest path, then pull each source down next to its first consumer.
        var rank = Array(repeating: 0, count: n)
        for v in sequence { for o in oriented where o.a == v && o.b != v { rank[o.b] = max(rank[o.b], rank[v] + 1) } }
        for v in sequence.reversed() where !oriented.contains(where: { $0.b == v && $0.a != v }) {
            if let first = oriented.filter({ $0.a == v && $0.b != v }).map({ rank[$0.b] }).min(), first - 1 > rank[v] { rank[v] = first - 1 }
        }

        // 3. Long edges pass through one placeholder per layer they cross.
        var vertexNode: [Int?] = nodes.indices.map { $0 }
        var vertexEdge: [Int?] = Array(repeating: nil, count: n)
        var vertexRank = rank
        var chains: [[Int]] = []
        for (i, o) in oriented.enumerated() {
            guard o.a != o.b else { chains.append([o.a]); continue }
            var chain = [o.a]
            for r in (rank[o.a] + 1)..<rank[o.b] {
                vertexNode.append(nil); vertexEdge.append(i); vertexRank.append(r)
                chain.append(vertexRank.count - 1)
            }
            chain.append(o.b)
            chains.append(chain)
        }
        let count = vertexRank.count
        var up = Array(repeating: [Int](), count: count), down = Array(repeating: [Int](), count: count)
        for chain in chains where chain.count > 1 {
            for (x, y) in zip(chain, chain.dropFirst()) { down[x].append(y); up[y].append(x) }
        }
        var layers = Array(repeating: [Int](), count: (rank.max() ?? 0) + 1)
        var seen = Array(repeating: false, count: count)
        func place(_ v: Int) {
            guard !seen[v] else { return }
            seen[v] = true
            layers[vertexRank[v]].append(v)
            for w in down[v] { place(w) }
        }
        for v in sequence { place(v) }
        for v in 0..<count where !seen[v] { place(v) }

        // 4. Order each layer by the mean position of its neighbours; keep subgraphs together.
        let group: [Int?] = (0..<count).map { v in
            if let m = vertexNode[v] { return outermost(nodes[m].cluster) }
            let e = edges[vertexEdge[v]!]
            let a = outermost(nodes[e.from].cluster), b = outermost(nodes[e.to].cluster)
            return a == b ? a : nil
        }
        func crossings(_ order: [[Int]]) -> Int {
            var index = Array(repeating: 0, count: count)
            for layer in order { for (i, v) in layer.enumerated() { index[v] = i } }
            var total = 0
            for r in 0..<max(0, order.count - 1) {
                var pairs: [(Int, Int)] = []
                for v in order[r] { for w in down[v] { pairs.append((index[v], index[w])) } }
                for i in 0..<pairs.count { for j in (i + 1)..<pairs.count where (pairs[i].0 - pairs[j].0) * (pairs[i].1 - pairs[j].1) < 0 { total += 1 } }
            }
            return total
        }
        func sweep(_ order: inout [[Int]], downward: Bool) {
            guard order.count > 1 else { return }
            var index = Array(repeating: 0, count: count)
            for layer in order { for (i, v) in layer.enumerated() { index[v] = i } }
            for r in downward ? Array(1..<order.count) : Array((0..<order.count - 1).reversed()) {
                var value = [Int: Double](), sum = [Int: Double](), members = [Int: Double]()
                for v in order[r] {
                    let near = downward ? up[v] : down[v]
                    value[v] = near.isEmpty ? Double(index[v]) : near.map { Double(index[$0]) }.reduce(0, +) / Double(near.count)
                    if let g = group[v] { sum[g, default: 0] += value[v]!; members[g, default: 0] += 1 }
                }
                func key(_ v: Int) -> Double { group[v].map { sum[$0]! / members[$0]! } ?? value[v]! }
                order[r].sort { a, b in
                    if key(a) != key(b) { return key(a) < key(b) }
                    if group[a] != group[b] { return (group[a] ?? -1) < (group[b] ?? -1) }
                    if value[a]! != value[b]! { return value[a]! < value[b]! }
                    return index[a] < index[b]
                }
                for (i, v) in order[r].enumerated() { index[v] = i }
            }
        }
        sweep(&layers, downward: true)
        var best = layers, fewest = crossings(layers)
        for round in 1..<12 {
            sweep(&layers, downward: round % 2 == 0)
            let c = crossings(layers)
            if c < fewest { best = layers; fewest = c }
        }
        layers = best

        // 5. Across the flow: each vertex moves toward its neighbours, as close as the order allows.
        let width: [CGFloat] = (0..<count).map { v in vertexNode[v].map { breadth(sizes[$0]) } ?? 0 }
        func separation(_ a: Int, _ b: Int) -> CGFloat {
            var s = (width[a] + width[b]) / 2 + (vertexNode[a] != nil && vertexNode[b] != nil ? 30 : 16)
            if group[a] != group[b] && (group[a] != nil || group[b] != nil) { s += 18 }
            return s
        }
        var x = Array(repeating: CGFloat(0), count: count)
        for layer in layers {
            var cursor: CGFloat = 0
            for (i, v) in layer.enumerated() {
                if i > 0 { cursor += separation(layer[i - 1], v) }
                x[v] = cursor
            }
        }
        // Weighted isotonic regression: the closest positions to the targets that keep order and spacing.
        func fit(_ layer: [Int], target: [CGFloat], weight: [CGFloat]) {
            guard !layer.isEmpty else { return }
            var offset = Array(repeating: CGFloat(0), count: layer.count)
            for i in 1..<max(1, layer.count) { offset[i] = offset[i - 1] + separation(layer[i - 1], layer[i]) }
            var blocks: [(value: CGFloat, weight: CGFloat, size: Int)] = []
            for i in layer.indices {
                var block = (value: target[i] - offset[i], weight: weight[i], size: 1)
                while let last = blocks.last, last.value > block.value {
                    let total = last.weight + block.weight
                    block = ((last.value * last.weight + block.value * block.weight) / total, total, last.size + block.size)
                    blocks.removeLast()
                }
                blocks.append(block)
            }
            var i = 0
            for block in blocks { for _ in 0..<block.size { x[layer[i]] = block.value + offset[i]; i += 1 } }
        }
        for round in 0..<18 {
            let order = round % 2 == 0 ? Array(layers.indices) : Array(layers.indices.reversed())
            for r in order {
                var target: [CGFloat] = [], weight: [CGFloat] = []
                for v in layers[r] {
                    let side = round < 12 ? (round % 2 == 0 ? up[v] : down[v]) : up[v] + down[v]
                    let near = side.isEmpty ? up[v] + down[v] : side
                    target.append(near.isEmpty ? x[v] : near.map { x[$0] }.reduce(0, +) / CGFloat(near.count))
                    weight.append(vertexNode[v] == nil ? 4 : 1)
                }
                fit(layers[r], target: target, weight: weight)
            }
        }
        // A long edge reads best as one straight lane: line up its placeholders where the layers allow it.
        var slot = Array(repeating: 0, count: count)
        for layer in layers { for (i, v) in layer.enumerated() { slot[v] = i } }
        for chain in chains where chain.count > 3 {
            let lane = chain.dropFirst().dropLast()
            let xs = lane.map { x[$0] }.sorted()
            // The range every layer leaves for this lane; if they overlap, one straight line fits.
            var low = -CGFloat.infinity, high = CGFloat.infinity
            for v in lane {
                let layer = layers[vertexRank[v]], i = slot[v]
                if i > 0 { low = max(low, x[layer[i - 1]] + separation(layer[i - 1], v)) }
                if i + 1 < layer.count { high = min(high, x[layer[i + 1]] - separation(v, layer[i + 1])) }
            }
            if low <= high {
                let candidate = min(max(xs[xs.count / 2], low), high)
                for v in lane { x[v] = candidate }
            }
        }

        // 6. Along the flow.
        let labelled = edges.contains { !$0.label.isEmpty }
        let step: CGFloat = (horizontal ? 52 : 34) + (labelled ? 18 : 0) + (clusters.isEmpty ? 0 : 16)
        var top: [CGFloat] = [], thickness: [CGFloat] = []
        var along: CGFloat = 0
        for layer in layers {
            let t = layer.compactMap { vertexNode[$0] }.map { depth(sizes[$0]) }.max() ?? 0
            top.append(along); thickness.append(t)
            along += t + step
        }
        var frames = Array(repeating: CGRect.zero, count: n)
        for v in 0..<count {
            guard let m = vertexNode[v] else { continue }
            let r = vertexRank[v], b = breadth(sizes[m]), d = depth(sizes[m])
            frames[m] = CGRect(x: x[v] - b / 2, y: top[r] + (thickness[r] - d) / 2, width: b, height: d)
        }

        // 7. Routes: leave from the bottom, enter at the top, curve between layers, run straight through them.
        var parallel = [String: [Int]]()
        for (i, o) in oriented.enumerated() where o.a != o.b { parallel["\(o.a)>\(o.b)", default: []].append(i) }
        var drawn: [Route] = []
        for (i, o) in oriented.enumerated() {
            if o.a == o.b {
                let r = frames[o.a]
                let a = CGPoint(x: r.maxX, y: r.midY - 6), b = CGPoint(x: r.maxX, y: r.midY + 6)
                drawn.append(Route(pieces: [Piece(a: a, b: b, c1: CGPoint(x: r.maxX + 30, y: r.midY - 22), c2: CGPoint(x: r.maxX + 30, y: r.midY + 22))],
                                   label: CGPoint(x: r.maxX + 34, y: r.midY)))
                continue
            }
            let siblings = parallel["\(o.a)>\(o.b)"]!
            let shift = (CGFloat(siblings.firstIndex(of: i)!) - CGFloat(siblings.count - 1) / 2) * 10
            let chain = chains[i]
            var pieces: [Piece] = []
            var cursor = CGPoint(x: x[chain[0]] + shift, y: frames[o.a].maxY)
            for v in chain.dropFirst() {
                let enter: CGPoint, leave: CGPoint?
                if let m = vertexNode[v] {
                    enter = CGPoint(x: x[v] + shift, y: frames[m].minY); leave = nil
                } else {
                    let r = vertexRank[v]
                    enter = CGPoint(x: x[v], y: top[r]); leave = CGPoint(x: x[v], y: top[r] + thickness[r])
                }
                let bend = (enter.y - cursor.y) / 2
                pieces.append(Piece(a: cursor, b: enter, c1: CGPoint(x: cursor.x, y: cursor.y + bend), c2: CGPoint(x: enter.x, y: enter.y - bend)))
                cursor = enter
                if let leave, leave.y > enter.y { pieces.append(Piece(a: enter, b: leave)); cursor = leave }
                else if let leave { cursor = leave }
            }
            let curves = pieces.filter { $0.c1 != nil }
            let middle = curves[curves.count / 2]
            let label = CGPoint(x: (middle.a.x + 3 * middle.c1!.x + 3 * middle.c2!.x + middle.b.x) / 8,
                                y: (middle.a.y + 3 * middle.c1!.y + 3 * middle.c2!.y + middle.b.y) / 8)
            if o.reversed { pieces = pieces.reversed().map { $0.reversed() } }
            drawn.append(Route(pieces: pieces, label: label))
        }

        // 8. Turn for left-to-right graphs, then frame the subgraphs.
        func turn(_ p: CGPoint) -> CGPoint { horizontal ? CGPoint(x: p.y, y: p.x) : p }
        func turn(_ r: CGRect) -> CGRect { horizontal ? CGRect(x: r.minY, y: r.minX, width: r.height, height: r.width) : r }
        for m in 0..<n { nodes[m].frame = turn(frames[m]) }
        routes = drawn.map { Route(pieces: $0.pieces.map { $0.moved(turn) }, label: turn($0.label)) }
        for c in clusters.indices.reversed() {
            var area = nodes.filter { $0.cluster == c }.reduce(CGRect.null) { $0.union($1.frame) }
            for child in clusters.indices where clusters[child].parent == c && !clusters[child].frame.isNull { area = area.union(clusters[child].frame) }
            guard !area.isNull else { continue }
            let title = Self.measure(clusters[c].title, font: Self.titleFont)
            var frame = CGRect(x: area.minX - 12, y: area.minY - 14 - title.height, width: area.width + 24, height: area.height + 24 + title.height)
            frame.size.width = max(frame.width, title.width + 24)
            // A frame that would cover a node of another group says nothing true: leave it out.
            let covers = nodes.indices.contains { !inside($0, c) && nodes[$0].frame.intersects(frame) }
            clusters[c].frame = covers ? .null : frame
        }

        // 9. Margins.
        var bounds = nodes.reduce(CGRect.null) { $0.union($1.frame) }
        for cluster in clusters where !cluster.frame.isNull { bounds = bounds.union(cluster.frame) }
        for route in routes {
            for piece in route.pieces { for p in [piece.a, piece.b] + [piece.c1, piece.c2].compactMap({ $0 }) { bounds = bounds.union(CGRect(origin: p, size: .zero)) } }
        }
        let dx = 14 - bounds.minX, dy = 8 - bounds.minY
        func shift(_ p: CGPoint) -> CGPoint { CGPoint(x: p.x + dx, y: p.y + dy) }
        for m in 0..<n { nodes[m].frame = nodes[m].frame.offsetBy(dx: dx, dy: dy) }
        for c in clusters.indices where !clusters[c].frame.isNull { clusters[c].frame = clusters[c].frame.offsetBy(dx: dx, dy: dy) }
        routes = routes.map { Route(pieces: $0.pieces.map { $0.moved(shift) }, label: shift($0.label)) }
        size = CGSize(width: ceil(bounds.width + 28), height: ceil(bounds.height + 16))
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

    override func draw(_ dirtyRect: NSRect) {
        // The code block can be wider than the graph: keep the graph in the middle.
        let inset = max(0, floor((bounds.width - graph.size.width) / 2))
        if inset > 0 {
            let move = NSAffineTransform()
            move.translateX(by: inset, yBy: 0)
            move.concat()
        }
        let ink = NSColor(Palette.ink)
        let line = ink.withAlphaComponent(0.55)
        let fill = NSColor(Palette.blue).withAlphaComponent(0.09)
        let stroke = NSColor(Palette.blue).withAlphaComponent(0.55)

        for cluster in graph.clusters where !cluster.frame.isNull {
            let r = cluster.frame
            let path = NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8)
            ink.withAlphaComponent(0.035).setFill(); path.fill()
            ink.withAlphaComponent(0.22).setStroke(); path.lineWidth = 1; path.setLineDash([4, 3], count: 2, phase: 0); path.stroke()
            let attributes: [NSAttributedString.Key: Any] = [.font: MermaidGraph.titleFont, .foregroundColor: ink.withAlphaComponent(0.7)]
            (cluster.title as NSString).draw(at: CGPoint(x: r.minX + 10, y: r.minY + 6), withAttributes: attributes)
        }

        for (edge, route) in zip(graph.edges, graph.routes) {
            guard let first = route.pieces.first else { continue }
            let path = NSBezierPath()
            path.lineWidth = edge.thick ? 2 : 1.2
            path.lineJoinStyle = .round
            if edge.dashed { path.setLineDash([4, 3], count: 2, phase: 0) }
            path.move(to: first.a)
            for piece in route.pieces {
                if let c1 = piece.c1, let c2 = piece.c2 { path.curve(to: piece.b, controlPoint1: c1, controlPoint2: c2) }
                else { path.line(to: piece.b) }
            }
            line.setStroke()
            path.stroke()
            if edge.arrow {
                let end = route.end, from = route.approach
                let angle = atan2(end.y - from.y, end.x - from.x)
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
                let mid = route.label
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
            let r = node.frame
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
