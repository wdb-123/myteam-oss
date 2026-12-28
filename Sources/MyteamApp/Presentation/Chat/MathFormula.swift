import SwiftUI

/// LaTeX in replies. Formulas are taken out before Markdown parsing, so `_` and
/// `\` inside them survive, and each is replaced by one private-use character.
/// A formula is laid out once per size and drawn as a cached image.
@MainActor enum MathFormula {
    struct Entry { let tex: String; let display: Bool }
    private static let base: UInt32 = 0xF0000
    private static var entries: [Entry] = []
    private static var codes: [String: Character] = [:]

    static func token(_ tex: String, display: Bool) -> Character {
        let key = (display ? "D" : "I") + tex
        if let code = codes[key] { return code }
        guard entries.count < 65_000, let scalar = Unicode.Scalar(base + UInt32(entries.count)) else { return "?" }
        let code = Character(scalar)
        entries.append(Entry(tex: tex, display: display))
        codes[key] = code
        return code
    }

    static func entry(_ character: Character) -> Entry? {
        guard character.unicodeScalars.count == 1, let v = character.unicodeScalars.first?.value,
              v >= base, Int(v - base) < entries.count else { return nil }
        return entries[Int(v - base)]
    }

    static func contains(_ text: String) -> Bool {
        !entries.isEmpty && text.unicodeScalars.contains { $0.value >= base && $0.value < base + UInt32(entries.count) }
    }

    // MARK: Extraction

    /// Replace `$…$`, `$$…$$`, `\(…\)` and `\[…\]` outside code with tokens.
    static func extract(_ source: String) -> String {
        guard source.contains("$") || source.contains("\\(") || source.contains("\\[") else { return source }
        let lines = source.split(separator: "\n", omittingEmptySubsequences: false)
        var output = [String]()
        var fence: String?
        var i = 0
        while i < lines.count {
            let line = lines[i]
            let trimmed = line.drop(while: { $0 == " " })
            if let open = fence {
                output.append(String(line))
                if trimmed.hasPrefix(open), trimmed.drop(while: { $0 == open.first }).allSatisfy(\.isWhitespace) { fence = nil }
                i += 1
                continue
            }
            if let mark = trimmed.first, mark == "`" || mark == "~" {
                let run = trimmed.prefix { $0 == mark }
                if run.count >= 3 { fence = String(run); output.append(String(line)); i += 1; continue }
            }
            if let next = block(lines, at: i, into: &output) { i = next; continue }
            let converted = inline(line)
            // A paragraph that is only a display formula becomes its own block.
            let bare = converted.trimmingCharacters(in: .whitespaces)
            if bare.count == 1, let only = bare.first, entry(only)?.display == true {
                output += ["", converted, ""]
            } else {
                output.append(converted)
            }
            i += 1
        }
        return output.joined(separator: "\n")
    }

    /// A display formula whose delimiters sit on different lines.
    private static func block(_ lines: [Substring], at i: Int, into output: inout [String]) -> Int? {
        let line = lines[i]
        let trimmed = line.drop(while: { $0 == " " })
        for (open, close) in [("$$", "$$"), ("\\[", "\\]")] where trimmed.hasPrefix(open) {
            let rest = trimmed.dropFirst(open.count)
            guard !rest.contains(close) else { return nil }
            var body = [String(rest)]
            var j = i + 1
            while j < lines.count, j - i <= 60 {
                if let end = lines[j].range(of: close) {
                    body.append(String(lines[j][..<end.lowerBound]))
                    let tex = body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !tex.isEmpty else { return nil }
                    let indent = String(line.prefix { $0 == " " })
                    output += ["", indent + String(token(tex, display: true)), ""]
                    let after = lines[j][end.upperBound...].trimmingCharacters(in: .whitespaces)
                    if !after.isEmpty { output.append(indent + inline(Substring(after))) }
                    return j + 1
                }
                if lines[j].trimmingCharacters(in: .whitespaces).isEmpty { return nil }
                body.append(String(lines[j]))
                j += 1
            }
            return nil
        }
        return nil
    }

    private static func inline(_ line: Substring) -> String {
        var out = ""
        var s = line[...]
        func isSpace(_ c: Character?) -> Bool { c == nil || c!.isWhitespace }
        while let c = s.first {
            if c == "`" {
                let run = s.prefix { $0 == "`" }
                let rest = s.dropFirst(run.count)
                if let end = rest.range(of: String(run)) {
                    out += s[..<end.upperBound]
                    s = s[end.upperBound...]
                } else {
                    out += run
                    s = rest
                }
                continue
            }
            if c == "\\", let next = s.dropFirst().first {
                if next == "(" || next == "[" {
                    let close = next == "(" ? "\\)" : "\\]"
                    let body = s.dropFirst(2)
                    if let end = body.range(of: close) {
                        let tex = body[..<end.lowerBound].trimmingCharacters(in: .whitespaces)
                        if !tex.isEmpty {
                            out.append(token(tex, display: next == "["))
                            s = body[end.upperBound...]
                            continue
                        }
                    }
                }
                out += s.prefix(2)
                s = s.dropFirst(2)
                continue
            }
            if c == "$" {
                if s.hasPrefix("$$") {
                    let body = s.dropFirst(2)
                    if let end = body.range(of: "$$") {
                        let tex = body[..<end.lowerBound].trimmingCharacters(in: .whitespaces)
                        if !tex.isEmpty {
                            out.append(token(tex, display: true))
                            s = body[end.upperBound...]
                            continue
                        }
                    }
                    out += "$$"
                    s = body
                    continue
                }
                // Pandoc's rule: no space inside the delimiters, no digit right after the closing one.
                let body = s.dropFirst()
                if let first = body.first, !first.isWhitespace {
                    var index = body.startIndex
                    var found: Substring.Index?
                    while index < body.endIndex {
                        let ch = body[index]
                        if ch == "\\" { index = body.index(after: index); if index < body.endIndex { index = body.index(after: index) }; continue }
                        if ch == "$" {
                            let before = body[body.index(before: index)]
                            let after = body.index(after: index) < body.endIndex ? body[body.index(after: index)] : nil
                            if index > body.startIndex, !before.isWhitespace, !(after?.isNumber ?? false) { found = index }
                            break
                        }
                        index = body.index(after: index)
                    }
                    if let end = found {
                        out.append(token(String(body[..<end]), display: false))
                        s = body[body.index(after: end)...]
                        continue
                    }
                }
            }
            out.append(c)
            s = s.dropFirst()
        }
        return out
    }

    // MARK: Output

    struct Rendered { let image: NSImage; let descent: CGFloat }
    private final class Box: NSObject { let value: Rendered; init(_ v: Rendered) { value = v } }
    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 2_000
        return cache
    }()

    static func render(_ entry: Entry, size: CGFloat) -> Rendered {
        let key = "\(entry.display ? "D" : "I")\(size)|\(entry.tex)" as NSString
        if let hit = cache.object(forKey: key) { return hit.value }
        let points = entry.display ? size * 1.12 : size
        var parser = MathParser(entry.tex)
        var box = MathLayout(size: points, display: entry.display).layout(parser.parse())
        box.ascent = max(box.ascent, points * 0.72)
        box.descent = max(box.descent, points * 0.22)
        let pad: CGFloat = 1
        let width = ceil(box.width + pad * 2), height = ceil(box.ascent + box.descent + 2)
        let drawn = box
        let image = NSImage(size: CGSize(width: width, height: height), flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            let ink = NSColor(Palette.ink).cgColor
            context.setFillColor(ink)
            context.setStrokeColor(ink)
            drawn.draw(in: context, at: CGPoint(x: pad, y: drawn.descent + 1))
            return true
        }
        image.accessibilityDescription = entry.tex
        let result = Rendered(image: image, descent: drawn.descent + 1)
        cache.setObject(Box(result), forKey: key)
        return result
    }

    /// Swap tokens in AppKit text for image attachments that keep the paragraph's attributes.
    static func resolve(_ text: NSMutableAttributedString, size: CGFloat) {
        guard contains(text.string) else { return }
        let string = text.string as NSString
        var location = string.length
        while location > 0 {
            let range = string.rangeOfComposedCharacterSequence(at: location - 1)
            location = range.location
            guard let entry = entry(Character(string.substring(with: range))) else { continue }
            let rendered = render(entry, size: size)
            let attachment = NSTextAttachment()
            attachment.image = rendered.image
            attachment.bounds = CGRect(x: 0, y: -rendered.descent, width: rendered.image.size.width, height: rendered.image.size.height)
            let piece = NSMutableAttributedString(attachment: attachment)
            let attributes = text.attributes(at: range.location, effectiveRange: nil)
            piece.addAttributes(attributes.filter { $0.key != .attachment }, range: NSRange(location: 0, length: piece.length))
            text.replaceCharacters(in: range, with: piece)
        }
    }

    /// SwiftUI text with formulas inline. Text without formulas is passed through untouched.
    static func text(_ value: AttributedString, size: CGFloat) -> Text {
        guard contains(String(value.characters)) else { return Text(value) }
        var result = Text(verbatim: "")
        var start = value.startIndex
        var index = value.startIndex
        while index < value.endIndex {
            let next = value.characters.index(after: index)
            if let entry = entry(value.characters[index]) {
                if start < index { result = Text("\(result)\(Text(AttributedString(value[start..<index])))") }
                let rendered = render(entry, size: size)
                let image = Text(Image(nsImage: rendered.image)).baselineOffset(-rendered.descent)
                result = Text("\(result)\(image)")
                start = next
            }
            index = next
        }
        if start < value.endIndex { result = Text("\(result)\(Text(AttributedString(value[start..<value.endIndex])))") }
        return result
    }
}

// MARK: - Parsing

indirect enum MathNode {
    case symbol(String, MathLayout.Kind)
    case group([MathNode])
    case scripts(MathNode, sup: MathNode?, sub: MathNode?)
    case fraction(MathNode, MathNode)
    case root(MathNode, index: MathNode?)
    case text(String, MathLayout.Font)
    case accent(MathNode, String)
    case fenced(String, [MathNode], String)
    case space(CGFloat)
    case table([[[MathNode]]], String, String, align: String)
    case styled([MathNode], MathLayout.Font)
}

struct MathParser {
    private var chars: [Character]
    private var i = 0
    init(_ tex: String) { chars = Array(tex) }

    static let greek: [String: String] = [
        "alpha": "α", "beta": "β", "gamma": "γ", "delta": "δ", "epsilon": "ϵ", "varepsilon": "ε", "zeta": "ζ", "eta": "η",
        "theta": "θ", "vartheta": "ϑ", "iota": "ι", "kappa": "κ", "lambda": "λ", "mu": "μ", "nu": "ν", "xi": "ξ", "pi": "π",
        "varpi": "ϖ", "rho": "ρ", "varrho": "ϱ", "sigma": "σ", "varsigma": "ς", "tau": "τ", "upsilon": "υ", "phi": "ϕ",
        "varphi": "φ", "chi": "χ", "psi": "ψ", "omega": "ω",
        "Gamma": "Γ", "Delta": "Δ", "Theta": "Θ", "Lambda": "Λ", "Xi": "Ξ", "Pi": "Π", "Sigma": "Σ", "Upsilon": "Υ",
        "Phi": "Φ", "Psi": "Ψ", "Omega": "Ω",
    ]
    static let symbols: [String: (String, MathLayout.Kind)] = [
        "times": ("×", .bin), "cdot": ("⋅", .bin), "pm": ("±", .bin), "mp": ("∓", .bin), "div": ("÷", .bin), "ast": ("∗", .bin),
        "star": ("⋆", .bin), "circ": ("∘", .bin), "bullet": ("∙", .bin), "oplus": ("⊕", .bin), "otimes": ("⊗", .bin),
        "odot": ("⊙", .bin), "cup": ("∪", .bin), "cap": ("∩", .bin), "setminus": ("∖", .bin), "wedge": ("∧", .bin),
        "land": ("∧", .bin), "vee": ("∨", .bin), "lor": ("∨", .bin),
        "leq": ("≤", .rel), "le": ("≤", .rel), "geq": ("≥", .rel), "ge": ("≥", .rel), "neq": ("≠", .rel), "ne": ("≠", .rel),
        "approx": ("≈", .rel), "equiv": ("≡", .rel), "sim": ("∼", .rel), "simeq": ("≃", .rel), "cong": ("≅", .rel),
        "propto": ("∝", .rel), "ll": ("≪", .rel), "gg": ("≫", .rel), "in": ("∈", .rel), "notin": ("∉", .rel), "ni": ("∋", .rel),
        "subset": ("⊂", .rel), "subseteq": ("⊆", .rel), "supset": ("⊃", .rel), "supseteq": ("⊇", .rel),
        "to": ("→", .rel), "rightarrow": ("→", .rel), "leftarrow": ("←", .rel), "gets": ("←", .rel),
        "Rightarrow": ("⇒", .rel), "Leftarrow": ("⇐", .rel), "leftrightarrow": ("↔", .rel), "Leftrightarrow": ("⇔", .rel),
        "iff": ("⟺", .rel), "implies": ("⟹", .rel), "mapsto": ("↦", .rel), "longrightarrow": ("⟶", .rel),
        "Longrightarrow": ("⟹", .rel), "uparrow": ("↑", .rel), "downarrow": ("↓", .rel), "perp": ("⊥", .rel),
        "parallel": ("∥", .rel), "mid": ("∣", .rel), "models": ("⊨", .rel), "vdash": ("⊢", .rel), "coloneqq": ("≔", .rel),
        "triangleq": ("≜", .rel), "doteq": ("≐", .rel), "prec": ("≺", .rel), "succ": ("≻", .rel),
        "infty": ("∞", .ord), "partial": ("∂", .ord), "nabla": ("∇", .ord), "forall": ("∀", .ord), "exists": ("∃", .ord),
        "emptyset": ("∅", .ord), "varnothing": ("∅", .ord), "neg": ("¬", .ord), "lnot": ("¬", .ord), "angle": ("∠", .ord),
        "triangle": ("△", .ord), "hbar": ("ℏ", .ord), "ell": ("ℓ", .ord), "Re": ("ℜ", .ord), "Im": ("ℑ", .ord),
        "aleph": ("ℵ", .ord), "prime": ("′", .ord), "top": ("⊤", .ord), "bot": ("⊥", .ord), "dagger": ("†", .ord),
        "ldots": ("…", .inner), "dots": ("…", .inner), "cdots": ("⋯", .inner), "vdots": ("⋮", .ord), "ddots": ("⋱", .ord),
        "langle": ("⟨", .open), "rangle": ("⟩", .close), "lceil": ("⌈", .open), "rceil": ("⌉", .close),
        "lfloor": ("⌊", .open), "rfloor": ("⌋", .close), "lbrace": ("{", .open), "rbrace": ("}", .close),
        "{": ("{", .open), "}": ("}", .close), "|": ("‖", .ord), "Vert": ("‖", .ord), "vert": ("|", .ord),
        "lVert": ("‖", .open), "rVert": ("‖", .close), "lvert": ("|", .open), "rvert": ("|", .close),
        "lbrack": ("[", .open), "rbrack": ("]", .close), "backslash": ("\\", .ord),
        "ominus": ("⊖", .bin), "diamond": ("⋄", .bin), "lesssim": ("≲", .rel), "gtrsim": ("≳", .rel), "preceq": ("⪯", .rel),
        "succeq": ("⪰", .rel), "nmid": ("∤", .rel), "longleftarrow": ("⟵", .rel), "hookrightarrow": ("↪", .rel),
        "leadsto": ("⇝", .rel), "nearrow": ("↗", .rel), "searrow": ("↘", .rel), "therefore": ("∴", .rel), "because": ("∵", .rel),
        "dotsc": ("…", .inner), "dotsb": ("⋯", .inner), "ddagger": ("‡", .ord), "nexists": ("∄", .ord), "wp": ("℘", .ord),
        "square": ("□", .ord), "checkmark": ("✓", .ord), "imath": ("ı", .ord), "jmath": ("ȷ", .ord), "sharp": ("♯", .ord),
        "flat": ("♭", .ord), "degree": ("°", .ord),
        "bigvee": ("⋁", .large), "bigwedge": ("⋀", .large), "bigsqcup": ("⨆", .large),
        "colon": (":", .punct), "#": ("#", .ord), "%": ("%", .ord), "&": ("&", .ord), "_": ("_", .ord), "$": ("$", .ord),
        "sum": ("∑", .large), "prod": ("∏", .large), "coprod": ("∐", .large), "int": ("∫", .integral),
        "iint": ("∬", .integral), "iiint": ("∭", .integral), "oint": ("∮", .integral), "bigcup": ("⋃", .large),
        "bigcap": ("⋂", .large), "bigoplus": ("⨁", .large), "bigotimes": ("⨂", .large),
    ]
    static let operators: Set<String> = [
        "sin", "cos", "tan", "cot", "sec", "csc", "arcsin", "arccos", "arctan", "sinh", "cosh", "tanh", "log", "ln", "lg",
        "exp", "det", "dim", "ker", "deg", "gcd", "hom", "arg", "Pr", "sgn", "tr", "diag", "rank", "softmax",
        "sign", "sigmoid",
    ]
    static let limitOperators: Set<String> = ["lim", "max", "min", "sup", "inf", "argmax", "argmin", "limsup", "liminf"]
    static let spaces: [String: CGFloat] = [",": 3, ":": 4, ">": 4, ";": 5, "!": -3, " ": 6, "quad": 18, "qquad": 36,
                                             "enspace": 9, "thinspace": 3, "medspace": 4, "thickspace": 5]

    private var done: Bool { i >= chars.count }

    mutating func parse() -> [MathNode] {
        let nodes = parseList(until: nil)
        return nodes
    }

    private mutating func skipSpaces() { while !done, chars[i].isWhitespace { i += 1 } }

    private mutating func command() -> String {
        // After the backslash.
        guard !done else { return "" }
        if !chars[i].isLetter { i += 1; return String(chars[i - 1]) }
        let start = i
        while !done, chars[i].isLetter { i += 1 }
        return String(chars[start..<i])
    }

    /// Read until `}` or `\right` or `\end`, or the end of `stop` (for `&` and `\\` handled by tables).
    private mutating func parseList(until stop: Character?, table: Bool = false) -> [MathNode] {
        var nodes: [MathNode] = []
        while !done {
            let c = chars[i]
            if let stop, c == stop { return nodes }
            if table && c == "&" { return nodes }
            if c == "\\", i + 1 < chars.count {
                let save = i
                i += 1
                let name = command()
                if name == "right" || name == "end" || (table && name == "\\") { i = save; return nodes }
                if let node = parseCommand(name) { nodes.append(node) }
                continue
            }
            i += 1
            switch c {
            case "{": nodes.append(.group(parseList(until: "}"))); if !done { i += 1 }
            case "}": continue
            case "^", "_":
                let arg = argument()
                let base = nodes.popLast() ?? .group([])
                if case .scripts(let b, var sup, var sub) = base, (c == "^" ? sup : sub) == nil {
                    if c == "^" { sup = arg } else { sub = arg }
                    nodes.append(.scripts(b, sup: sup, sub: sub))
                } else {
                    nodes.append(.scripts(base, sup: c == "^" ? arg : nil, sub: c == "_" ? arg : nil))
                }
            case "'":
                let base = nodes.popLast() ?? .group([])
                nodes.append(.scripts(base, sup: .symbol("′", .ord), sub: nil))
            case "~": nodes.append(.space(6))
            case _ where c.isWhitespace: continue
            case _ where c.isLetter && c.isASCII: nodes.append(.symbol(String(c), .variable))
            case _ where c.isNumber || c == ".":
                var number = String(c)
                while !done, chars[i].isNumber || chars[i] == "." && i + 1 < chars.count && chars[i + 1].isNumber { number.append(chars[i]); i += 1 }
                nodes.append(.symbol(number, .ord))
            case "+", "*": nodes.append(.symbol(c == "*" ? "∗" : "+", .bin))
            case "-": nodes.append(.symbol("−", .bin))
            case "=", "<", ">": nodes.append(.symbol(String(c), .rel))
            case "(", "[": nodes.append(.symbol(String(c), .open))
            case ")", "]": nodes.append(.symbol(String(c), .close))
            case ",", ";": nodes.append(.symbol(String(c), .punct))
            case ":": nodes.append(.symbol(":", .rel))
            case "|": nodes.append(.symbol("|", .ord))
            default: nodes.append(.symbol(String(c), c.isLetter ? .variable : .ord))
            }
        }
        return nodes
    }

    private mutating func argument() -> MathNode {
        skipSpaces()
        guard !done else { return .group([]) }
        let c = chars[i]
        if c == "{" { i += 1; let list = parseList(until: "}"); if !done { i += 1 }; return .group(list) }
        if c == "\\" { i += 1; return parseCommand(command()) ?? .group([]) }
        i += 1
        if c.isLetter && c.isASCII { return .symbol(String(c), .variable) }
        if c == "-" { return .symbol("−", .ord) }
        return .symbol(String(c), .ord)
    }

    private mutating func rawArgument() -> String {
        skipSpaces()
        guard !done else { return "" }
        if chars[i] != "{" { i += 1; return String(chars[i - 1]) }
        i += 1
        var depth = 1, start = i
        while !done {
            if chars[i] == "{" { depth += 1 } else if chars[i] == "}" { depth -= 1; if depth == 0 { break } }
            i += 1
        }
        let value = String(chars[start..<min(i, chars.count)])
        if !done { i += 1 }
        start = 0
        return value
    }

    private mutating func delimiter() -> String {
        skipSpaces()
        guard !done else { return "" }
        if chars[i] == "\\" {
            i += 1
            let name = command()
            switch name {
            case "{", "lbrace": return "{"
            case "}", "rbrace": return "}"
            case "langle": return "⟨"
            case "rangle": return "⟩"
            case "|", "Vert", "lVert", "rVert": return "‖"
            case "vert", "lvert", "rvert": return "|"
            case "lbrack": return "["
            case "rbrack": return "]"
            case "lfloor": return "⌊"
            case "rfloor": return "⌋"
            case "lceil": return "⌈"
            case "rceil": return "⌉"
            default: return ""
            }
        }
        i += 1
        return chars[i - 1] == "." ? "" : String(chars[i - 1])
    }

    private mutating func parseCommand(_ name: String) -> MathNode? {
        if let letter = Self.greek[name] {
            return .symbol(letter, name.first!.isUppercase ? .ord : .variable)
        }
        if let (glyph, kind) = Self.symbols[name] { return .symbol(glyph, kind) }
        if let width = Self.spaces[name] { return .space(width) }
        if Self.operators.contains(name) { return .text(name, .roman) }
        if Self.limitOperators.contains(name) { return .symbol(name == "argmax" ? "arg max" : name == "argmin" ? "arg min" : name, .limits) }
        switch name {
        case "frac", "dfrac", "tfrac", "cfrac":
            let top = argument(), bottom = argument()
            return .fraction(top, bottom)
        case "binom":
            let top = argument(), bottom = argument()
            return .fenced("(", [.table([[[top]], [[bottom]]], "", "", align: "c")], ")")
        case "sqrt":
            skipSpaces()
            var index: MathNode?
            if !done, chars[i] == "[" { i += 1; index = .group(parseList(until: "]")); if !done { i += 1 } }
            return .root(argument(), index: index)
        case "text", "textrm", "textnormal", "mbox", "textit", "textbf":
            return .text(rawArgument(), name == "textbf" ? .bold : name == "textit" ? .italic : .roman)
        case "operatorname":
            let value = rawArgument()
            return Self.limitOperators.contains(value) ? .symbol(value, .limits) : .text(value, .roman)
        case "mathrm", "mathsf", "mathtt": return .styled([argument()], .roman)
        case "mathit": return .styled([argument()], .italic)
        case "mathbf", "bm", "boldsymbol", "mathbold": return .styled([argument()], name == "mathbf" ? .bold : .boldItalic)
        case "mathbb": return .styled([argument()], .blackboard)
        case "mathcal", "mathscr": return .styled([argument()], .script)
        case "hat", "widehat": return .accent(argument(), "^")
        case "bar", "overline": return .accent(argument(), "‾")
        case "vec", "overrightarrow": return .accent(argument(), "→")
        case "tilde", "widetilde": return .accent(argument(), "~")
        case "dot": return .accent(argument(), "˙")
        case "ddot": return .accent(argument(), "¨")
        case "underline": return argument()
        case "left":
            let open = delimiter()
            let inner = parseList(until: nil)
            var close = ""
            if !done, chars[i] == "\\" {
                let save = i
                i += 1
                if command() == "right" { close = delimiter() } else { i = save }
            }
            return .fenced(open, inner, close)
        case "right": return nil
        case "big", "Big", "bigg", "Bigg", "bigl", "bigr", "Bigl", "Bigr", "biggl", "biggr", "Biggl", "Biggr":
            let d = delimiter()
            return d.isEmpty ? nil : .symbol(d, name.hasSuffix("l") ? .open : name.hasSuffix("r") ? .close : .ord)
        case "displaystyle", "textstyle", "scriptstyle", "limits", "nolimits", "nonumber", "notag", "label", "tag":
            if ["label", "tag"].contains(name) { _ = rawArgument() }
            return nil
        case "begin":
            let environment = rawArgument().replacingOccurrences(of: "*", with: "")
            if environment == "array" { _ = rawArgument() }
            let rows = tableRows()
            // Consume `\end{…}`.
            if !done, chars[i] == "\\" { i += 1; _ = command(); _ = rawArgument() }
            switch environment {
            case "pmatrix": return .fenced("(", [.table(rows, "", "", align: "c")], ")")
            case "bmatrix": return .fenced("[", [.table(rows, "", "", align: "c")], "]")
            case "Bmatrix": return .fenced("{", [.table(rows, "", "", align: "c")], "}")
            case "vmatrix": return .fenced("|", [.table(rows, "", "", align: "c")], "|")
            case "Vmatrix": return .fenced("‖", [.table(rows, "", "", align: "c")], "‖")
            case "cases": return .fenced("{", [.table(rows, "", "", align: "l")], "")
            case "aligned", "align", "split", "gathered", "gather", "alignedat", "eqnarray":
                return .table(rows, "", "", align: environment.hasPrefix("gather") ? "c" : "rl")
            default: return .table(rows, "", "", align: "c")
            }
        case "\\": return .space(0)
        default:
            return .text("\\" + name, .roman)
        }
    }

    private mutating func tableRows() -> [[[MathNode]]] {
        var rows: [[[MathNode]]] = []
        var row: [[MathNode]] = []
        while !done {
            row.append(parseList(until: nil, table: true))
            guard !done else { break }
            if chars[i] == "&" { i += 1; continue }
            // `\\` or `\end`
            let save = i
            i += 1
            let name = command()
            if name == "\\" {
                rows.append(row); row = []
                skipSpaces()
                if !done, chars[i] == "[" { while !done, chars[i] != "]" { i += 1 }; i += 1 }
                continue
            }
            i = save
            break
        }
        if !(row.count == 1 && row[0].isEmpty) || rows.isEmpty { rows.append(row) }
        return rows
    }
}

// MARK: - Layout

struct MathBox: @unchecked Sendable {
    enum Item {
        case line(CTLine, CGPoint)
        case rule(CGRect)
        case stroke([CGPoint], CGFloat)
        case curve([CGPoint], CGFloat)
    }
    var width: CGFloat = 0
    var ascent: CGFloat = 0
    var descent: CGFloat = 0
    var items: [Item] = []

    func shifted(_ dx: CGFloat, _ dy: CGFloat) -> [Item] {
        items.map {
            switch $0 {
            case .line(let l, let p): .line(l, CGPoint(x: p.x + dx, y: p.y + dy))
            case .rule(let r): .rule(r.offsetBy(dx: dx, dy: dy))
            case .stroke(let points, let w): .stroke(points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }, w)
            case .curve(let points, let w): .curve(points.map { CGPoint(x: $0.x + dx, y: $0.y + dy) }, w)
            }
        }
    }

    mutating func append(_ other: MathBox, gap: CGFloat = 0, raise: CGFloat = 0) {
        items += other.shifted(width + gap, raise)
        width += gap + other.width
        ascent = max(ascent, other.ascent + raise)
        descent = max(descent, other.descent - raise)
    }

    func draw(in context: CGContext, at origin: CGPoint) {
        for item in items {
            switch item {
            case .line(let line, let p):
                context.textPosition = CGPoint(x: origin.x + p.x, y: origin.y + p.y)
                CTLineDraw(line, context)
            case .rule(let r):
                context.fill(r.offsetBy(dx: origin.x, dy: origin.y))
            case .stroke(let points, let width), .curve(let points, let width):
                guard let first = points.first else { continue }
                context.setLineWidth(width)
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.beginPath()
                context.move(to: CGPoint(x: origin.x + first.x, y: origin.y + first.y))
                if case .curve = item, points.count == 3 {
                    context.addQuadCurve(to: CGPoint(x: origin.x + points[2].x, y: origin.y + points[2].y),
                                         control: CGPoint(x: origin.x + points[1].x, y: origin.y + points[1].y))
                } else {
                    for p in points.dropFirst() { context.addLine(to: CGPoint(x: origin.x + p.x, y: origin.y + p.y)) }
                }
                context.strokePath()
            }
        }
    }
}

struct MathLayout {
    enum Kind { case ord, variable, bin, rel, open, close, punct, inner, large, integral, limits }
    enum Font { case roman, italic, bold, boldItalic, blackboard, script }
    let size: CGFloat
    let display: Bool

    init(size: CGFloat, display: Bool) {
        self.size = size
        self.display = display
    }

    private static let blackboard: [Character: String] = ["C": "ℂ", "H": "ℍ", "N": "ℕ", "P": "ℙ", "Q": "ℚ", "R": "ℝ", "Z": "ℤ"]
    private static let scriptHoles: [Character: String] = ["B": "ℬ", "E": "ℰ", "F": "ℱ", "H": "ℋ", "I": "ℐ", "L": "ℒ", "M": "ℳ", "R": "ℛ"]

    static func font(_ style: Font, _ points: CGFloat) -> NSFont {
        let name: String = switch style {
        case .italic: "STIXTwoText-Italic"
        case .bold: "STIXTwoText-Bold"
        case .boldItalic: "STIXTwoText-BoldItalic"
        default: "STIXTwoText"
        }
        return NSFont(name: name, size: points) ?? .systemFont(ofSize: points)
    }

    static func symbolFont(_ points: CGFloat) -> NSFont {
        NSFont(name: "STIXTwoMath-Regular", size: points) ?? .systemFont(ofSize: points)
    }

    private func glyphs(_ text: String, font: NSFont) -> MathBox {
        let string = NSAttributedString(string: text, attributes: [
            .font: font, NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true,
        ])
        let line = CTLineCreateWithAttributedString(string)
        let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
        var box = MathBox(width: width, ascent: max(bounds.maxY, font.xHeight), descent: max(0, -bounds.minY))
        box.items = [.line(line, .zero)]
        return box
    }

    private func styled(_ text: String, _ style: Font, _ points: CGFloat) -> String {
        switch style {
        case .blackboard:
            return text.map { c -> String in
                if let hole = Self.blackboard[c] { return hole }
                guard let a = c.asciiValue, c.isUppercase, let scalar = Unicode.Scalar(0x1D538 + UInt32(a - 65)) else { return String(c) }
                return String(Character(scalar))
            }.joined()
        case .script:
            return text.map { c -> String in
                if let hole = Self.scriptHoles[c] { return hole }
                guard let a = c.asciiValue, c.isUppercase, let scalar = Unicode.Scalar(0x1D49C + UInt32(a - 65)) else { return String(c) }
                return String(Character(scalar))
            }.joined()
        default: return text
        }
    }

    func layout(_ nodes: [MathNode]) -> MathBox {
        list(nodes, level: 0, style: nil, display: display)
    }

    private func scale(_ level: Int) -> CGFloat { level == 0 ? 1 : level == 1 ? 0.72 : 0.58 }

    private func list(_ nodes: [MathNode], level: Int, style: Font?, display: Bool) -> MathBox {
        let points = size * scale(level)
        var box = MathBox()
        var previous: Kind?
        for (index, node) in nodes.enumerated() {
            let (child, kind0) = one(node, level: level, style: style, display: display)
            var kind = kind0
            // A leading or post-operator minus is unary.
            if kind == .bin, previous == nil || [.bin, .rel, .open, .punct].contains(previous!) { kind = .ord }
            if kind == .bin, index == nodes.count - 1 { kind = .ord }
            var gap: CGFloat = 0
            if let previous, level == 0 {
                let medium = points * 4 / 18, thick = points * 5 / 18, thin = points * 3 / 18
                if kind == .rel || previous == .rel { gap = previous == .rel && kind == .rel ? 0 : thick }
                else if kind == .bin || previous == .bin { gap = medium }
                else if previous == .punct { gap = thin }
                else if [.large, .integral, .limits].contains(previous) && kind != .punct && kind != .close { gap = thin }
                else if kind == .limits || kind == .large { gap = thin }
                else if previous == .inner || kind == .inner { gap = thin }
            } else if previous == .punct { gap = points * 2 / 18 }
            if case .space = node { gap = 0 }
            box.append(child, gap: gap)
            previous = kind
        }
        return box
    }

    private func one(_ node: MathNode, level: Int, style: Font?, display: Bool) -> (MathBox, Kind) {
        let points = size * scale(level)
        let axis = points * 0.25
        let rule = max(0.7, points * 0.055)
        switch node {
        case .symbol(let text, let kind):
            switch kind {
            case .variable:
                let font = Self.font(style == .bold ? .bold : style == .roman ? .roman : style == .boldItalic ? .boldItalic : .italic, points)
                var box = glyphs(styled(text, style ?? .italic, points), font: font)
                if text.count == 1, text.first!.isLetter { box.width += points * 0.03 }
                return (box, .ord)
            case .large, .integral:
                let big = points * (display && level == 0 ? (kind == .integral ? 1.75 : 1.45) : 1.12)
                var box = glyphs(text, font: Self.symbolFont(big))
                // Centre the operator on the math axis.
                let raise = axis - (box.ascent - box.descent) / 2
                box.items = box.shifted(0, raise)
                box.ascent += raise; box.descent -= raise
                return (box, kind)
            case .limits:
                return (glyphs(text, font: Self.font(.roman, points)), .limits)
            default:
                let font = text.unicodeScalars.allSatisfy({ $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil) })
                    ? Self.font(style == .bold ? .bold : .roman, points) : Self.symbolFont(points)
                return (glyphs(styled(text, style ?? .roman, points), font: font), kind)
            }
        case .group(let list): return (self.list(list, level: level, style: style, display: display), .ord)
        case .styled(let list, let font): return (self.list(list, level: level, style: font, display: display), .ord)
        case .text(let value, let font):
            let operatorName = font == .roman && MathParser.operators.contains(value)
            return (glyphs(value, font: Self.font(font, points)), operatorName ? .limits : .ord)
        case .space(let width): return (MathBox(width: points * width / 18), .ord)
        case .scripts(let baseNode, let supNode, let subNode):
            var (base, kind) = one(baseNode, level: level, style: style, display: display)
            let inner = min(level + 1, 2)
            let sup = supNode.map { list([$0], level: inner, style: style, display: false) }
            let sub = subNode.map { list([$0], level: inner, style: style, display: false) }
            if (kind == .large || kind == .limits) && display && level == 0 {
                // Limits above and below.
                let width = max(base.width, sup?.width ?? 0, sub?.width ?? 0)
                var box = MathBox(width: width, ascent: base.ascent, descent: base.descent)
                box.items = base.shifted((width - base.width) / 2, 0)
                if let sup {
                    let lift = base.ascent + points * 0.12 + sup.descent
                    box.items += sup.shifted((width - sup.width) / 2, lift)
                    box.ascent = lift + sup.ascent
                }
                if let sub {
                    let drop = base.descent + points * 0.1 + sub.ascent
                    box.items += sub.shifted((width - sub.width) / 2, -drop)
                    box.descent = drop + sub.descent
                }
                return (box, kind)
            }
            let small = size * scale(inner)
            var up = max(points * 0.38, base.ascent - small * 0.38)
            var down = max(points * 0.2, base.descent + small * 0.12)
            if kind == .integral { base.width -= points * 0.08 }
            if let sup, let sub {
                let clearance = (up - sup.descent) - (sub.ascent - down)
                if clearance < points * 0.12 { let extra = points * 0.12 - clearance; up += extra / 2; down += extra / 2 }
            }
            var box = base
            let start = base.width
            var width = start
            if let sup {
                box.items += sup.shifted(start + (kind == .integral ? points * 0.12 : 0), up)
                box.ascent = max(box.ascent, up + sup.ascent)
                box.descent = max(box.descent, sup.descent - up)
                width = max(width, start + sup.width)
            }
            if let sub {
                box.items += sub.shifted(start, -down)
                box.descent = max(box.descent, down + sub.descent)
                box.ascent = max(box.ascent, sub.ascent - down)
                width = max(width, start + sub.width)
            }
            box.width = width + points * 0.04
            return (box, kind == .integral || kind == .large || kind == .limits ? kind : .ord)
        case .fraction(let topNode, let bottomNode):
            let inner = display && level == 0 ? 0 : min(level + 1, 2)
            let top = list([topNode], level: inner, style: style, display: display)
            let bottom = list([bottomNode], level: inner, style: style, display: display)
            let pad = points * 0.12
            let width = max(top.width, bottom.width) + pad * 2
            let gap = points * (display && level == 0 ? 0.18 : 0.1)
            var box = MathBox(width: width)
            let topLift = axis + rule / 2 + gap + top.descent
            let bottomDrop = -axis + rule / 2 + gap + bottom.ascent
            box.items = top.shifted((width - top.width) / 2, topLift) + bottom.shifted((width - bottom.width) / 2, -bottomDrop)
            box.items.append(.rule(CGRect(x: pad * 0.5, y: axis - rule / 2, width: width - pad, height: rule)))
            box.ascent = topLift + top.ascent
            box.descent = bottomDrop + bottom.descent
            box.width += points * 0.06
            return (box, .inner)
        case .root(let radicandNode, let indexNode):
            let radicand = list([radicandNode], level: level, style: style, display: display)
            let gap = points * 0.12
            let top = radicand.ascent + gap + rule
            let bottom = radicand.descent
            let hook = points * 0.5
            var box = MathBox(width: hook + radicand.width + points * 0.1, ascent: top + rule, descent: bottom)
            var lead: CGFloat = 0
            var index: MathBox?
            if let indexNode {
                let value = list([indexNode], level: 2, style: style, display: false)
                lead = max(0, value.width - hook * 0.45)
                index = value
            }
            box.items = radicand.shifted(lead + hook, 0)
            box.items.append(.stroke([
                CGPoint(x: lead, y: axis * 0.9), CGPoint(x: lead + hook * 0.22, y: axis * 1.2),
                CGPoint(x: lead + hook * 0.5, y: -bottom), CGPoint(x: lead + hook * 0.92, y: top - rule / 2),
                CGPoint(x: lead + hook + radicand.width + points * 0.06, y: top - rule / 2),
            ], rule))
            if let index { box.items += index.shifted(0, axis * 1.3 + index.descent); box.ascent = max(box.ascent, axis * 1.3 + index.descent + index.ascent) }
            box.width += lead
            return (box, .ord)
        case .accent(let baseNode, let mark):
            let base = list([baseNode], level: level, style: style, display: display)
            var box = base
            let y = base.ascent + points * 0.08
            switch mark {
            case "‾":
                box.items.append(.rule(CGRect(x: points * 0.04, y: y, width: base.width - points * 0.04, height: rule)))
                box.ascent = y + rule
            case "→":
                let w = max(base.width, points * 0.5), x0 = (base.width - w) / 2, h = points * 0.12
                box.items.append(.stroke([CGPoint(x: x0, y: y + h), CGPoint(x: x0 + w, y: y + h)], rule))
                box.items.append(.stroke([CGPoint(x: x0 + w - h * 1.4, y: y + h * 2), CGPoint(x: x0 + w, y: y + h), CGPoint(x: x0 + w - h * 1.4, y: y)], rule))
                box.ascent = y + h * 2
            case "^", "~":
                let w = max(points * 0.42, min(base.width, points * 1.6)), x0 = (base.width - w) / 2 + points * 0.05, h = points * 0.16
                if mark == "^" {
                    box.items.append(.stroke([CGPoint(x: x0, y: y), CGPoint(x: x0 + w / 2, y: y + h), CGPoint(x: x0 + w, y: y)], rule))
                } else {
                    box.items.append(.curve([CGPoint(x: x0, y: y), CGPoint(x: x0 + w / 4, y: y + h * 2.2), CGPoint(x: x0 + w / 2, y: y + h / 2)], rule))
                    box.items.append(.curve([CGPoint(x: x0 + w / 2, y: y + h / 2), CGPoint(x: x0 + w * 3 / 4, y: y - h * 1.2), CGPoint(x: x0 + w, y: y + h)], rule))
                }
                box.ascent = y + h + rule
            default:
                let dot = glyphs(mark, font: Self.font(.roman, points))
                let lift = base.ascent - points * 0.45
                box.items += dot.shifted((base.width - dot.width) / 2 + points * 0.05, lift)
                box.ascent = max(base.ascent, lift + dot.ascent)
            }
            return (box, .ord)
        case .fenced(let open, let content, let close):
            let inner = list(content, level: level, style: style, display: display)
            let half = max(inner.ascent - axis, inner.descent + axis, points * 0.5) + points * 0.08
            let simple = half <= points * 0.62
            var box = MathBox()
            func side(_ glyph: String, opening: Bool) {
                guard !glyph.isEmpty else { return }
                if simple { box.append(glyphs(glyph, font: Self.symbolFont(points))); return }
                box.append(delimiter(glyph, opening: opening, top: axis + half, bottom: axis - half, points: points))
            }
            side(open, opening: true)
            box.append(inner, gap: points * 0.06)
            box.width += points * 0.06
            side(close, opening: false)
            return (box, .inner)
        case .table(let rows, _, _, let align):
            let cells = rows.map { row in row.map { list($0, level: level, style: style, display: display) } }
            let columns = cells.map(\.count).max() ?? 0
            var widths = Array(repeating: CGFloat(0), count: columns)
            for row in cells { for (c, cell) in row.enumerated() { widths[c] = max(widths[c], cell.width) } }
            let heights = cells.map { row in (row.map(\.ascent).max() ?? points * 0.7, row.map(\.descent).max() ?? points * 0.2) }
            let rowGap = points * (display ? 0.4 : 0.25)
            let colGap = align == "rl" ? 0 : points * 0.9
            let total = heights.reduce(0) { $0 + $1.0 + $1.1 } + rowGap * CGFloat(max(0, rows.count - 1))
            var box = MathBox()
            box.width = widths.reduce(0, +) + colGap * CGFloat(max(0, columns - 1)) + (align == "rl" ? points * 0.3 * CGFloat(columns / 2) : 0)
            var y = total / 2 + axis
            for (r, row) in cells.enumerated() {
                y -= heights[r].0
                var x: CGFloat = 0
                for c in 0..<columns {
                    if c < row.count {
                        let cell = row[c]
                        let mode: Character = align == "rl" ? (c % 2 == 0 ? "r" : "l") : align.first ?? "c"
                        let dx = mode == "r" ? widths[c] - cell.width : mode == "l" ? 0 : (widths[c] - cell.width) / 2
                        box.items += cell.shifted(x + dx, y)
                    }
                    x += widths[c] + colGap + (align == "rl" && c % 2 == 1 ? points * 0.3 : 0)
                }
                y -= heights[r].1 + rowGap
            }
            box.ascent = total / 2 + axis
            box.descent = total / 2 - axis
            return (box, .ord)
        }
    }

    /// Delimiters drawn as paths, so they stretch to any height.
    private func delimiter(_ glyph: String, opening: Bool, top: CGFloat, bottom: CGFloat, points: CGFloat) -> MathBox {
        let width = points * 0.42
        let line = max(0.8, points * 0.06)
        var box = MathBox(width: width, ascent: top, descent: -bottom)
        let near = opening ? width * 0.25 : width * 0.75
        let far = opening ? width * 0.8 : width * 0.2
        let mid = (top + bottom) / 2
        switch glyph {
        case "(", ")":
            box.items = [.curve([CGPoint(x: far, y: top), CGPoint(x: near - (far - near) * 0.55, y: mid), CGPoint(x: far, y: bottom)], line)]
        case "[", "]", "⌈", "⌉", "⌊", "⌋":
            let hasTop = !"⌊⌋".contains(glyph), hasBottom = !"⌈⌉".contains(glyph)
            var path = hasTop ? [CGPoint(x: far, y: top), CGPoint(x: near, y: top)] : [CGPoint(x: near, y: top)]
            path.append(CGPoint(x: near, y: bottom))
            if hasBottom { path.append(CGPoint(x: far, y: bottom)) }
            box.items = [.stroke(path, line)]
        case "|":
            box.items = [.stroke([CGPoint(x: width / 2, y: top), CGPoint(x: width / 2, y: bottom)], line)]
        case "‖":
            box.items = [.stroke([CGPoint(x: width * 0.35, y: top), CGPoint(x: width * 0.35, y: bottom)], line),
                         .stroke([CGPoint(x: width * 0.65, y: top), CGPoint(x: width * 0.65, y: bottom)], line)]
        case "⟨", "⟩":
            box.items = [.stroke([CGPoint(x: far, y: top), CGPoint(x: near, y: mid), CGPoint(x: far, y: bottom)], line)]
        case "{", "}":
            let edge = opening ? width * 0.85 : width * 0.15, spine = width * 0.5, tip = opening ? width * 0.1 : width * 0.9
            box.items = [
                .curve([CGPoint(x: edge, y: top), CGPoint(x: spine, y: top), CGPoint(x: spine, y: top - (top - mid) * 0.3)], line),
                .stroke([CGPoint(x: spine, y: top - (top - mid) * 0.3), CGPoint(x: spine, y: mid + (top - mid) * 0.25)], line),
                .curve([CGPoint(x: spine, y: mid + (top - mid) * 0.25), CGPoint(x: spine, y: mid), CGPoint(x: tip, y: mid)], line),
                .curve([CGPoint(x: tip, y: mid), CGPoint(x: spine, y: mid), CGPoint(x: spine, y: mid - (mid - bottom) * 0.25)], line),
                .stroke([CGPoint(x: spine, y: mid - (mid - bottom) * 0.25), CGPoint(x: spine, y: bottom + (mid - bottom) * 0.3)], line),
                .curve([CGPoint(x: spine, y: bottom + (mid - bottom) * 0.3), CGPoint(x: spine, y: bottom), CGPoint(x: edge, y: bottom)], line),
            ]
        default:
            return glyphs(glyph, font: Self.symbolFont(points))
        }
        return box
    }
}
