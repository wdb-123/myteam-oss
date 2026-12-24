import SwiftUI
import MyteamCore

/// Foundation parses Markdown once. Keep the structure for native SwiftUI layout
/// instead of flattening paragraphs and table cells into a single Text.
@MainActor final class ReplyDocument {
    typealias Column = PresentationIntent.TableColumn
    // Measure mixed-script frames once, with the rest of the cached Markdown.
    @MainActor struct Code {
        nonisolated static let fontSize: CGFloat = 13
        let source: String
        let language: String
        let diagram: TextDiagram?
        /// Laid out once with the document, shared by the SwiftUI and AppKit replies.
        let panel: ChatCode

        init(_ source: String, language: String) {
            self.source = source
            self.language = language
            diagram = TextDiagram(source, language: language)
            panel = ChatCode(source: source, language: language, diagram: diagram)
        }
    }

    enum Content {
        case text(AttributedString, level: Int)
        case media(URL, String)
        case code(Code)
        case table([Column], [[AttributedString]])
        /// A display formula on its own line, as its MathFormula token.
        case math(Character)
        case rule
    }
    struct Block {
        let content: Content
        let quote: Bool
        let depth: Int
        let marker: String?
    }
    let blocks: [Block]
    private(set) lazy var chatParts = ChatPage.parts(blocks)
    private(set) lazy var longProse = LongReplyText.format(blocks)
    private(set) lazy var reportCharts = Self.charts(in: blocks)
    private static let cache: NSCache<NSString, ReplyDocument> = {
        let result = NSCache<NSString, ReplyDocument>()
        // A long conversation reopens dozens of replies. Parsing them again is the slow part.
        result.countLimit = 400
        result.totalCostLimit = 8_000_000
        return result
    }()

    static func parse(_ source: String) -> ReplyDocument {
        if let result = cache.object(forKey: source as NSString) { return result }
        let result = ReplyDocument(source)
        cache.setObject(result, forKey:source as NSString, cost:source.utf8.count)
        return result
    }

    private init(_ source: String) {
        let plain = Block(content:.text(AttributedString(MathFormula.extract(source)), level:0), quote:false, depth:0, marker:nil)
        let prepared = MathFormula.extract(source)
        guard let doc = try? AttributedString(markdown:prepared), !doc.characters.isEmpty else {
            blocks = [plain]
            return
        }
        var result: [Block] = []
        var seenItems = Set<Int>()
        let embedded = Set(doc.runs.compactMap { $0.imageURL })
        var previews = Set<URL>()
        var tableID: Int?
        var columns: [Column] = []
        var rows: [[AttributedString]] = []
        var tableQuote = false
        var tableDepth = 0
        var tableMedia: [(URL, String)] = []

        func finishTable() {
            if !rows.isEmpty {
                result.append(Block(content:.table(columns, rows), quote:tableQuote, depth:tableDepth, marker:nil))
                // Keep the original cells selectable. Give their previews room below
                // the table instead of squeezing an AVPlayer into a narrow column.
                for (url, title) in tableMedia {
                    result.append(Block(content:.media(url,title),quote:tableQuote,depth:tableDepth,marker:nil))
                }
                tableMedia.removeAll(keepingCapacity:true)
            }
            rows = []
            tableID = nil
        }

        for (intent, range) in doc.runs[\.presentationIntent] {
            let path = intent?.components ?? []
            let quote = path.contains { $0.kind == .blockQuote }
            let depth = path.filter { $0.kind == .orderedList || $0.kind == .unorderedList }.count
            let part = AttributedString(doc[range])
            if case .tableCell(let column) = path.first?.kind, path.count >= 3,
               case .table(let spec) = path[2].kind, spec.indices.contains(column) {
                if tableID != path[2].identity {
                    finishTable()
                    tableID = path[2].identity
                    columns = spec
                    tableQuote = quote
                    tableDepth = depth
                }
                let row: Int
                if case .tableRow(let index) = path[1].kind { row = index } else { row = 0 }
                while rows.count <= row { rows.append(Array(repeating: AttributedString(), count:columns.count)) }
                rows[row][column] = Self.inline(part)
                for run in part.runs {
                    guard let url = run.imageURL ?? run.link, Self.isLocalMedia(url),
                          (run.imageURL != nil || !embedded.contains(url)), previews.insert(url).inserted else { continue }
                    let caption = String(part[run.range].characters).replacingOccurrences(of:"\u{fffc}",with:"")
                    tableMedia.append((url,caption))
                }
                continue
            }
            finishTable()
            var marker: String?
            if let i = path.firstIndex(where: { if case .listItem = $0.kind { true } else { false } }),
               case .listItem(let ordinal) = path[i].kind, seenItems.insert(path[i].identity).inserted {
                marker = path.dropFirst(i+1).first?.kind == .orderedList ? "\(ordinal)." : "•"
            }
            let content: Content
            switch path.first?.kind {
            case .thematicBreak: content = .rule
            case .codeBlock(let language): content = .code(Code(String(part.characters), language: language ?? ""))
            case .paragraph? where part.characters.count == 1 && MathFormula.entry(part.characters.first!)?.display == true:
                content = .math(part.characters.first!)
            default:
                var level = 0
                if case .header(let value) = path.first?.kind { level = value }
                for (url, span) in part.runs[\.imageURL] {
                    let fragment = AttributedString(part[span])
                    let item: Content
                    if let url {
                        previews.insert(url)
                        item = .media(url, String(fragment.characters).replacingOccurrences(of:"\u{fffc}",with:""))
                    } else {
                        item = .text(Self.inline(fragment), level:level)
                    }
                    result.append(Block(content:item, quote:quote, depth:depth, marker:marker))
                    marker = nil
                    if url == nil {
                        for link in Self.mediaLinks(fragment) where !embedded.contains(link) && previews.insert(link).inserted {
                            result.append(Block(content: .media(link, ""), quote: quote, depth: depth, marker: nil))
                        }
                    }
                }
                continue
            }
            result.append(Block(content:content, quote:quote, depth:depth, marker:marker))
        }
        finishTable()
        blocks = result.isEmpty ? [plain] : result
    }

    // Many agents return a regular Markdown link or a single path in backticks.
    // Preserve their prose. Do not treat examples in fenced code as attachments.
    private static func isLocalMedia(_ url: URL) -> Bool {
        guard [nil, "file", "sandbox"].contains(url.scheme?.lowercased()), url.host?.isEmpty != false else { return false }
        let ext = url.pathExtension.lowercased()
        return ChatMovie.extensions.contains(ext) || ReplyPicture.extensions.contains(ext)
    }

    private static func mediaLinks(_ text: AttributedString) -> [URL] {
        var links = [URL]()
        func add(_ url: URL?) {
            if let url, isLocalMedia(url) { links.append(url) }
        }
        for run in text.runs {
            if let link = run.link { add(link); continue }
            let value = String(text[run.range].characters)
            guard value.contains(".") else { continue }
            let code = run.inlinePresentationIntent?.contains(.code) == true
            for line in value.split(whereSeparator: \.isNewline) {
                var path = line.trimmingCharacters(in: .whitespacesAndNewlines)
                if let colon = path.lastIndex(of: "：") {
                    path = path[path.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
                if !code && !path.hasPrefix("/") && path.contains(where: \.isWhitespace) { continue }
                add(URL(string: path))
            }
        }
        return links
    }

    private static func inline(_ input: AttributedString) -> AttributedString {
        var output = AttributedString()
        for run in input.runs {
            let intent = run.inlinePresentationIntent ?? []
            var part = AttributedString(input[run.range])
            part.presentationIntent = nil
            // No embedded downloads, local files or application URL handlers.
            part.imageURL = nil
            if let url = run.link, !["https","http"].contains(url.scheme?.lowercased() ?? "") || url.host == nil {
                part.link = nil
            }
            if intent.contains(.softBreak) { part = AttributedString("\n") }
            if intent.contains(.code) {
                part.font = Font.system(size:Code.fontSize, design:.monospaced)
                part.backgroundColor = Palette.ink.opacity(0.07)
            }
            output.append(part)
        }
        return output
    }
}
