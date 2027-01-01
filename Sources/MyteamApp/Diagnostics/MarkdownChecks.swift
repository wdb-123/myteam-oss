import SwiftUI
import MyteamCore

extension LaunchMyteam {
    @MainActor static func verifyMarkdown() {
        let paperLinks = ReplyDocument.parse("正文 https://arxiv.org/abs/2601.12345\n\n|论文|\n|---|\n|[读全文](https://arxiv.org/pdf/2601.12345v2.pdf)|")
        precondition(paperLinks.chatParts.count == 2 && paperLinks.chatParts.allSatisfy { $0.page == nil }, "paper links in prose and tables stay in Myteam")
        let source = "# 成本分析\n\n> 核心结论：成本上升。\n\n单位为万元。\n\n|年度|成本|\n|---|---|\n|2024|50|\n|2025|63|\n|2026|80|"
            + String(repeating: "\n\n成本明细及计算依据。", count: 50) + "\n\n## 附录"
        let document = ReplyDocument.parse(source)
        // Exercise the chat wrapper too. A collapsed preview omits the appendix.
        let chat = NSHostingView(rootView: ChatReply(source: source, directory: nil).frame(width: 600))
        let full = NSHostingView(rootView: MarkdownReply(source).frame(width: 600))
        precondition(ChatReply.preview(source) != nil && chat.fittingSize.height >= full.fittingSize.height,
                     "Long chat replies must show the whole report before any click")
        precondition(document.longProse == nil, "Tables keep their native Markdown layout")
        let page = document.chatParts.first!.page!
        precondition(page.rows.last?.cells.first?.string == "附录")
        precondition(page.rows.filter { $0.table != nil }.count == 4)
        let wide = page.layout(width: 600)
        let narrow = page.layout(width: 160)
        precondition(narrow.height >= wide.height && page.layout(width: 600).frames == wide.frames)
        precondition(narrow.frames.last?.maxY == narrow.height)
        let sample = ReplyDocument.parse(sampleReply).chatParts.first!.page!
        precondition(sample.rows.last?.code?.source.contains("Hello, Myteam!") == true)
        let mixed = ReplyDocument.parse("正文\n\n![图片](image.png)\n\n结尾")
        precondition(mixed.chatParts.count == 3 && mixed.chatParts[1].page == nil &&
                     mixed.chatParts[2].page?.rows.first?.cells.first?.string == "结尾")
        let long = ReplyDocument.parse(String(repeating: "### 标题\n\n**正文**与补充。\n\n", count: 40) + "最后一行")
        precondition(long.longProse?.content.string == String(repeating: "标题\n正文与补充。\n", count: 40) + "最后一行")
        verifyTextScale(document: document, long: long)
        let charts = document.reportCharts
        precondition(charts.count == 1 && charts[3]?.first?.unit == "万元" && charts[3]?.first?.isTrend == true)
        let week = ReplyDocument.parse(sampleReport).reportCharts
        precondition(week.count == 1 && week[2]?.count == 2 && week[2]?.first?.isTrend == true)
        precondition(ReportSeries.extract([["日期","数量"],["周日","3"],["星期天","4"]]).isEmpty)
        let media = ReplyDocument.parse("|素材|预览|\n|---|---|\n|图|![封面](cover.png)|\n|片|[短片](clip.mp4)|\n\n附录")
        guard media.blocks.count == 4, case .table(_,let cells) = media.blocks[0].content,
              case .media(let image, _) = media.blocks[1].content, image.lastPathComponent == "cover.png",
              case .media(let movie, _) = media.blocks[2].content, movie.lastPathComponent == "clip.mp4",
              case .text(let end,_) = media.blocks[3].content, String(end.characters) == "附录",
              media.reportCharts.isEmpty else { fatalError("Report media order") }
        let widths = ReplyTable.sizes(cells, available:420, fontSize:15)
        precondition(widths.count == 2 && abs(widths.reduce(0,+) - 420) < 1, "A report table spans the reading width: \(widths)")
        // The two tables from a real report: short cells stay together on a wide page.
        let models = [["项目","Q-VLA","W-WAM"],["主干模型","Qwen3-VL-8B","Wan2.2-TI2V-5B"],["动作专家","638M","638M"],
                      ["训练阶段预测未来画面","否","是"],["推理阶段生成未来画面","否","否"]].map { $0.map { AttributedString($0) } }
        let scores = [["测试","VLA","WAM"],["标准实机任务","72%","78%"],["存在干扰物的实机任务","26.67%","40%"]].map { $0.map { AttributedString($0) } }
        for table in [models, scores] {
            // A small table spans the page; every column gets its content width plus an equal share.
            let fit = ReplyTable.sizes(table, available:960, fontSize:15)
            let wider = ReplyTable.sizes(table, available:1_200, fontSize:15)
            let share = 240 / CGFloat(fit.count)
            precondition(abs(fit.reduce(0,+) - 960) < 1 && zip(fit,wider).allSatisfy { abs($1 - $0 - share) < 0.5 },
                         "A small report table spans the page with equal spare room: \(fit)")
        }
        precondition(ReplyTable.sizes(cells,available:100,fontSize:15).reduce(0,+) >= 128)
        // Long prose fills the reading width before it wraps; the short column keeps its width.
        let prose = [["项目","说明"],["应收账款",String(repeating: "客户已经拿到货但还没付的钱，年底要逐笔核对账龄。", count: 4)]].map { $0.map { AttributedString($0) } }
        let filled = ReplyTable.sizes(prose, available:740, fontSize:14)
        precondition(abs(filled.reduce(0,+) - 740) < 1 && filled[0] < 130, "A prose table spans the reading width: \(filled)")
        print("PASS: single report, inline plot, adaptive table, picture, movie and appendix")
        for view in [MarkdownReply(source), MarkdownReply(source, report: true)] {
            guard view.blocks.count == document.blocks.count,
                  case .text(let last, _) = view.blocks.last?.content,
                  String(last.characters) == "附录" else { fatalError("chat and board must show every block") }
        }
        let links = Workspace.ReportEntry.documents(in: "[表格](12月.xlsx) [原文](报告.md) [文档](../外部.docx)")
        precondition(links.count == 3 && links[0].lastPathComponent == "12月.xlsx")
        precondition(ProjectLocalFile.resolve(links[0], in: "/private/tmp")?.lastPathComponent == "12月.xlsx")
        precondition(ProjectLocalFile.resolve(links[2], in: "/private/tmp") == nil)
        let doc = ReplyDocument.parse(sampleReply)
        guard case .text(let first,_) = doc.blocks.first?.content,
              first.runs.first?.inlinePresentationIntent?.contains(.stronglyEmphasized) == true,
              case .table(let cols,let rows) = doc.blocks[1].content, cols.count == 2, rows.count == 6,
              String(rows[5][0].characters) == "图片与文字一起发送",
              case .code(let sample) = doc.blocks.last?.content, sample.language == "swift",
              sample.source.contains("print"), sample.diagram == nil else { fatalError("Markdown structure") }
        let other = ReplyDocument.parse("# 标题\n\n- **进度**\n- [说明](https://example.com)\n\n> 引用\n\n[本机](file:///tmp/test)")
        guard case .text(_,let heading) = other.blocks[0].content, heading == 1,
              other.blocks[1].marker == "•", other.blocks[3].quote,
              case .text(let last,_) = other.blocks[4].content, last.runs.first?.link == nil else { fatalError("Markdown safety") }
        print("PASS: bold, five-row table, list, quote, heading, code and blocked file links")
        let architecture = ReplyDocument.parse(sampleDiagram).blocks
        guard architecture.count == 3, case .rule = architecture[0].content,
              case .text(_, 3) = architecture[1].content, case .code(let code) = architecture[2].content,
              code.language == "text", let diagram = code.diagram,
              String(diagram.display.characters) == String(code.source.dropLast()),
              diagram.display.runs.contains(where: { ($0.kern ?? 0) > 0 }),
              code.source.contains("│    Initiative"), code.source.contains("┬"),
              TextDiagram(code.source, language: "swift") == nil,
              TextDiagram("┌──┐\n│中│\n└──┘", language: "") != nil,
              TextDiagram("┌──┐\n│中│", language: "text") == nil,
              TextDiagram("┌─┐ ┌─┐\n│A│ │B│\n└─┘ └─┘", language: "text") == nil,
              TextDiagram("├── Sources\n└── Tests", language: "text") == nil else {
            fatalError("Markdown text diagram detection and verbatim fallback")
        }
        print("PASS: mixed-width text diagrams, partial dividers and verbatim code fallback")
        verifyChatRendering()
    }

    /// Formulas, code alignment, Mermaid and the dispatch line after a task ends.
    @MainActor static func verifyChatRendering() {
        // Formulas: TeX delimiters become tokens; money, inline code and fences stay verbatim.
        precondition(MathFormula.extract("价格 $5 和 $10，单价 $3.5") == "价格 $5 和 $10，单价 $3.5")
        precondition(MathFormula.extract("`$x$` 与 ```$y$```") == "`$x$` 与 ```$y$```")
        precondition(MathFormula.extract("```text\na_{t} = $x$\n```") == "```text\na_{t} = $x$\n```")
        let inline = MathFormula.extract("设 $a_{t+h}$ 与 \\(\\alpha^2\\) 相加")
        let tokens = inline.filter { MathFormula.entry($0) != nil }
        precondition(tokens.count == 2 && MathFormula.entry(tokens.first!)?.tex == "a_{t+h}" &&
                     MathFormula.entry(tokens.last!)?.tex == "\\alpha^2" && inline.hasPrefix("设 ") && inline.hasSuffix(" 相加"))
        let formulas = ReplyDocument.parse("损失\n\n$$\n\\frac{1}{N}\\sum_{i=1}^{N} x_i^2\n$$\n\n\\[ \\sqrt{d_k} \\]\n\n和 $\\beta$。")
        guard formulas.blocks.count == 4, case .math(let display) = formulas.blocks[1].content,
              MathFormula.entry(display)?.tex == "\\frac{1}{N}\\sum_{i=1}^{N} x_i^2",
              case .math = formulas.blocks[2].content,
              case .text(let tail, _) = formulas.blocks[3].content,
              String(tail.characters).filter({ MathFormula.entry($0) != nil }).count == 1 else {
            fatalError("Display and inline formulas must become their own blocks and inline images")
        }
        let plain = MathFormula.render(.init(tex: "x", display: false), size: 14)
        let fraction = MathFormula.render(.init(tex: "\\frac{a+b}{c_1}", display: false), size: 14)
        let sum = MathFormula.render(.init(tex: "\\sum_{h=0}^{H-1} \\alpha_h", display: true), size: 14)
        precondition(fraction.image.size.height > plain.image.size.height && fraction.descent > plain.descent)
        precondition(sum.image.size.height > fraction.image.size.height && sum.image.size.width > 30)
        precondition(MathFormula.render(.init(tex: "\\frac{a+b}{c_1}", display: false), size: 14).image === fraction.image,
                     "Rendered formulas are cached")
        for name in ["lVert", "rVert", "lvert", "rvert", "lbrack", "rbrack", "preceq", "bigvee", "leadsto"] {
            precondition(MathParser.symbols[name] != nil, "\\\(name) is a known symbol, not printed as a command name")
        }
        var parser = MathParser("\\frac{a}{b} + \\sqrt{x}")
        guard case .fraction = parser.parse().first else { fatalError("\\frac parses as a fraction") }
        let page = ReplyDocument.parse(String(repeating: "长段落。\n\n", count: 30) + "公式 $E=mc^2$ 结束").chatParts.first!.page!
        precondition(page.rows.last!.cells.first!.containsAttachments(in: NSRange(location: 0, length: page.rows.last!.cells.first!.length)),
                     "Long replies show formulas as inline images too")
        print("PASS: inline and display LaTeX, money and code left verbatim, cached formula images")

        // Code: CJK takes exactly two cells, so frames and arrows line up with ASCII rows.
        func width(_ text: String) -> CGFloat {
            ChatCode.grid(text).boundingRect(with: CGSize(width: 10_000, height: 100), options: [.usesLineFragmentOrigin]).width
        }
        precondition(abs(width("[S1] 腕摄图像 ──→ ①│") - width("[S1] abcdefgh ──→ x|")) < 0.5)
        precondition(abs(width("力与状态▼") - width("abcdefgh▼")) < 0.5 && ChatCode.cells("中") == 2 && ChatCode.cells("▼") == 1)
        let statements = """
        ```text
        利润表：本月利润
              │ 利润计入"所有者权益"
              ▼
        资产负债表：资产 = 负债 + 权益
              ▲
              │ 期末现金 = 资产负债表上的"货币资金"
        现金流量表：本月现金增减
        ```
        """
        let cycle = """
        筹资（找钱） → 投资（买能力） → 经营（赚钱）
             ↑                                  │
             └──── 赚到的钱还债、分红、再投资 ←──┘
        """
        guard let ring = TextFlow(cycle, language: "text") else { fatalError("Cash flow cycle") }
        precondition(ring.nodes.map(\.title) == ["筹资","投资","经营"] && ring.nodes[1].detail == "买能力")
        precondition(ring.feedback == "赚到的钱还债、分红、再投资")
        precondition(TextFlow(String(cycle.dropLast()), language: "text") == nil)
        precondition(TextFlow(cycle, language: "swift") == nil)
        for width: CGFloat in [260, 390, 1080] {
            let drawing = ring.layout(width: width)
            precondition(drawing.arrows.count == 3 && drawing.returnPath.first?.x == drawing.boxes.last?.midX)
            precondition(drawing.arrows.last!.end.x <= drawing.boxes[0].midX)
            precondition(drawing.labels.allSatisfy { $0.1.minX >= 0 && $0.1.maxX <= width && $0.1.maxY <= drawing.height })
        }
        // A left-to-right process that continues on the next line, with a remark below it.
        let process = "设计版图 → 做掩膜 → 硅片清洗 → 热氧化 → 光刻 → 刻蚀\n→ 掺杂（扩散） → 栅氧化 → 金属化 → 退火 → 测试 → 封装\n（光刻和刻蚀每一层都要重复一次，简单 PMOS 一般是 4–5 层）"
        guard let chain = TextFlow(process, language: "") else { fatalError("Wrapped process") }
        precondition(chain.wraps && chain.nodes.count == 12 && chain.nodes[6].title == "掺杂" && chain.nodes[6].detail == "扩散")
        precondition(chain.note.hasPrefix("光刻和刻蚀") && chain.links.count == 11)
        for width: CGFloat in [200, 390, 780, 1080] {
            let drawing = chain.layout(width: width)
            precondition(drawing.boxes.count == 12 && drawing.arrows.count == 11)
            precondition(drawing.boxes.allSatisfy { $0.minX >= 0 && $0.maxX <= width && $0.maxY <= drawing.height })
            precondition(drawing.labels.allSatisfy { $0.1.minX >= 0 && $0.1.maxX <= width && $0.1.maxY <= drawing.height })
        }
        precondition(TextFlow("旧 → 新\n甲 → 乙 → 丙", language: "") == nil, "separate lines are separate mappings")
        precondition(TextFlow("A → B → C\n说明", language: "") == nil && TextFlow("A → B", language: "") == nil)
        precondition(TextFlow("A → B → C", language: "swift") == nil)
        let figures = ReplyDocument.parse(statements)
        guard case .code(let code) = figures.blocks.first?.content, let figure = code.panel.flow else {
            fatalError("The three statements form a diagram in a text fence")
        }
        precondition(figure.nodes.map(\.title) == ["利润表", "资产负债表", "现金流量表"])
        precondition(figure.nodes[1].detail == "资产 = 负债 + 权益")
        precondition(figure.links.map(\.forward) == [true, false])
        precondition(figure.links.map(\.caption) == ["利润计入\"所有者权益\"", "期末现金 = 资产负债表上的\"货币资金\""])
        precondition(code.panel.source == code.source && code.source.contains("▲"))
        let landscape = figure.layout(width: 1080), portrait = figure.layout(width: 360)
        precondition(landscape.arrows[0].start.x < landscape.arrows[0].end.x && landscape.arrows[1].start.x > landscape.arrows[1].end.x)
        precondition(portrait.arrows[0].start.y < portrait.arrows[0].end.y && portrait.arrows[1].start.y > portrait.arrows[1].end.y)
        precondition(code.panel.height(for: 360) > code.panel.height(for: 1080))
        let longReply = ReplyDocument.parse(statements + String(repeating: "\n\n说明文字。", count: 80))
        guard let sheet = longReply.chatParts.first?.page, let index = sheet.rows.firstIndex(where: { $0.code?.flow != nil }) else {
            fatalError("The diagram survives long reply pagination")
        }
        for width: CGFloat in [320, 560, 776, 1080] {
            let layout = figure.layout(width: width)
            precondition(layout.labels.allSatisfy { $0.1.minX >= 0 && $0.1.maxX <= width && $0.1.maxY <= layout.height })
            let frame = sheet.layout(width: width).frames[index]
            precondition(frame.height == code.panel.height(for: frame.width))
        }
        precondition(TextFlow(code.source, language: "swift") == nil)
        precondition(TextFlow("A\n↓", language: "text") == nil)
        precondition(TextFlow("A\n│\nB", language: "text") == nil)
        precondition(TextFlow("A\n↓   ↓\nB   C", language: "text") == nil)
        precondition(TextFlow("A\n↓\nB", language: "")?.links.first?.forward == true)
        let flow = ChatCode(source: "目录\n├── Sources\n└── Tests\n", language: "text", diagram: nil)
        precondition(flow.flow == nil)
        let style = flow.text.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        precondition(style?.lineSpacing == 0 && style?.maximumLineHeight == ChatCode.lineHeight, "Text diagrams use tight, fixed lines")
        precondition(flow.size.height <= ChatCode.lineHeight * 4 + 1)
        let wide = ChatCode(source: String(repeating: "很长的一行", count: 60), language: "text", diagram: nil)
        let host = ChatCodeView(wide, frame: NSRect(x: 0, y: 0, width: 400, height: wide.height))
        host.layoutSubtreeIfNeeded()
        precondition(host.subviews.contains { $0 is NSScrollView }, "Long code lines scroll instead of wrapping")
        host.copySource()
        precondition(NSPasteboard.general.string(forType: .string) == wide.source, "Copy button copies the original code")

        // Mermaid: flowcharts are drawn; other diagrams keep their source.
        guard let graph = MermaidGraph("graph TD\n  A[开始] --> B{判断}\n  B -->|是| C(执行)\n  B -- 否 --> D([结束])") else {
            fatalError("Mermaid flowchart parses")
        }
        precondition(graph.nodes.count == 4 && graph.edges.count == 3 && graph.edges[1].label == "是" && graph.edges[2].label == "否")
        precondition(graph.nodes[1].frame.minY > graph.nodes[0].frame.maxY && graph.nodes[2].frame.minY > graph.nodes[1].frame.maxY)
        precondition(MermaidGraph("graph LR\nA --> B")!.nodes[1].frame.minX > MermaidGraph("graph LR\nA --> B")!.nodes[0].frame.maxX)
        precondition(MermaidGraph("sequenceDiagram\nA->>B: hi") == nil)
        precondition(ChatCode(source: "graph TD\nA-->B\n", language: "mermaid", diagram: nil).graph != nil)
        // A feedback loop keeps its entry on top instead of sinking it below the loop.
        let loop = MermaidGraph("flowchart TD\nS[传感器] --> H[采集]\nH --> I[推理]\nI --> U[执行]\nU --> H")!
        precondition(loop.nodes[0].frame.maxY < loop.nodes[1].frame.minY && loop.nodes[1].frame.maxY < loop.nodes[3].frame.minY,
                     "Mermaid cycle keeps sources on top")
        // Subgraphs get a titled frame around their members.
        let grouped = MermaidGraph("flowchart TD\nA --> B\nsubgraph SO[\"C++ 推理 SO\"]\nB --> C\nend")!
        precondition(grouped.clusters.count == 1 && grouped.clusters[0].title == "C++ 推理 SO" &&
                     grouped.clusters[0].frame.contains(grouped.nodes[2].frame), "Mermaid subgraph frame")
        // A long edge runs in its own lane, never through the boxes it skips.
        let skip = MermaidGraph("flowchart TD\nA --> B\nB --> C\nC --> D\nA --> D")!
        for piece in skip.routes[3].pieces {
            for t in stride(from: CGFloat(0), through: 1, by: 0.1) {
                let c1 = piece.c1 ?? piece.a, c2 = piece.c2 ?? piece.b, u = 1 - t
                let p = CGPoint(x: u*u*u*piece.a.x + 3*u*u*t*c1.x + 3*u*t*t*c2.x + t*t*t*piece.b.x,
                                y: u*u*u*piece.a.y + 3*u*u*t*c1.y + 3*u*t*t*c2.y + t*t*t*piece.b.y)
                precondition(!skip.nodes[1].frame.insetBy(dx: 2, dy: 2).contains(p) && !skip.nodes[2].frame.insetBy(dx: 2, dy: 2).contains(p),
                             "Mermaid long edge avoids boxes")
            }
        }
        // Chat tables size columns by content instead of splitting the row evenly.
        let short = [NSAttributedString(string: "Qx"), NSAttributedString(string: "0.012")]
        let spread = ChatPage.columns([short, short], available: 700)
        precondition(abs(spread.reduce(0, +) - 700) <= 2 && spread.allSatisfy { $0 > 300 }, "A chat table spans the reading width: \(spread)")
        precondition(ChatPage.columns([[NSAttributedString(string: String(repeating: "长文本", count: 80))]], available: 300).map { abs($0 - 300) <= 1 } == [true],
                     "Long table text wraps within the chat width")
        print("PASS: CJK code alignment, fixed line height, horizontal scroll, copy, Mermaid layout and compact tables")

        // The dispatch line, quote and 换人 go away once the task ends; automatic and forwarded work keep it.
        precondition(AssignmentLine.shows(automatic: false, forwarded: false, branch: false, active: true, live: true))
        precondition(!AssignmentLine.shows(automatic: false, forwarded: false, branch: false, active: false, live: true))
        precondition(AssignmentLine.shows(automatic: true, forwarded: false, branch: false, active: false, live: true))
        precondition(AssignmentLine.shows(automatic: false, forwarded: true, branch: false, active: false, live: true))
        print("PASS: finished direct tasks drop the dispatch line and keep the user's bubble")
    }

    static let sampleDiagram = """
    ---

    ### 一、整体分层与数据流

    ```text
    ┌─────────────────────────────────────────────────────────────────────────┐
    │  MyteamApp (SwiftUI / AppKit / Metal / VideoToolbox)                    │
    │  工作台 Workbench/ClassicDesk · 日程 ScheduleCenter · 文件 FileBoard     │
    │  远程桌面 DesktopPanel/DesktopVideo · 宣发 MarketingStudio · 项目管理     │
    │  ─────────────────── 状态协调 ───────────────────                       │
    │  DemoStore (2,455 行) + StorePersistence + RunCoordinator + DeviceStore │
    ├──────────────────────────────────────┬──────────────────────────────────┤
    │  MyteamCore (纯领域逻辑与基础设施)     │  MyteamMemory (20 行 MCP 进程)    │
    │  · 路由/编排: Router, Workspace,     │  供外部 Codex/Cursor/Claude Code  │
    │    Initiative, Delegation, Squad     │  通过 stdio 调用 MemoryInterface  │
    │  · 引擎适配: AgentClient/AgentAdapter├──────────────────────────────────┤
    │  · 记忆/检索: ProjectMemory, Handoff │  MyteamUnzst (C, -O2, 353 行)     │
    │    ToolHistory, SessionCatalog,Search│  解压 Codex 打包的 zstd 会话文件   │
    │  · 业务/能力: Business, Customer,    ├──────────────────────────────────┤
    │    Routine, Capability, Marketing    │  Support/Windows (236 行)         │
    │  · 远控协议: RemoteDesktop (SSH/VNC) │  MyteamVideoHost.cs + 安装脚本     │
    │  · 安全/并发: Vault, ProjectWriteLock│  (DXGI/NVENC 伴生端, 走 5901)     │
    ├──────────────────────────────────────┴──────────────────────────────────┤
    │  持久化: TeamDatabase (SQLite + JSON 混合，36 张表) + DatabaseWriteQueue │
    │  外部依赖: 本机 CLI (codex / cursor-agent / claude) · macOS Keychain     │
    │            · SSH 隧道 · 公开搜索/发布官方 API · 项目内 设备运维/*.md      │
    └─────────────────────────────────────────────────────────────────────────┘
    ```
    """

    static let sampleReport = """
    # 内容表现周报

    本周视频播放量连续增长，周四达到 **1,650 次**。下表使用演示数据。

    | 日期 | 播放量（次） | 完播率 | 内容主题 |
    | :--- | ---: | ---: | :--- |
    | 周一 | 820 | 32% | 工作台导览 |
    | 周二 | 1050 | 38% | 创建第一个项目 |
    | 周三 | 1320 | 43% | 团队协作与日程安排 |
    | 周四 | 1650 | 48% | 查看项目交付成果 |

    ## 素材回顾

    ![工作台画面](宣传片/制作文件/ui/desk-0.png)

    ![Myteam 产品短片](宣传片/Myteam-30秒宣传片.mp4)

    > 下周可以对比不同视频开场对完播率的影响。
    """

    static let sampleReply = """
    **附件功能已验证。** 输入框支持文字和图片。

    | 功能 | 当前状态 |
    |---|---|
    | 文字输入、@员工 | ✅ 支持 |
    | ⌘V 粘贴截图 | ✅ 支持 |
    | 拖拽图片或文件 | ✅ 支持 |
    | 上传 PDF、Excel 等附件 | 文字型 PDF，暂不支持 Excel |
    | 图片与文字一起发送 | ✅ 支持 |

    ## 下一步

    - 选择员工，粘贴截图。
    - 使用 `Shift + 回车` 换行。

    > 发送前请核对收件人。

    ```swift
    print("Hello, Myteam!")
    ```
    """
}

extension LaunchMyteam {
    /// ⌘+ / ⌘− change every text style together, chat replies included, and stay within range.
    @MainActor static func verifyTextScale(document: ReplyDocument, long: ReplyDocument) {
        func points(_ text: NSAttributedString?) -> CGFloat? {
            guard let text, text.length > 0 else { return nil }
            return (text.attribute(.font, at: text.length - 1, effectiveRange: nil) as? NSFont)?.pointSize
        }
        let normal = document.chatParts(1).first!.page!
        let large = document.chatParts(1.5).first!.page!
        precondition(points(normal.rows.last?.cells.first).map { abs($0 - 14 * 1.25) < 0.01 } == true, "heading at 100%")
        precondition(points(large.rows.last?.cells.first).map { abs($0 - 21 * 1.25) < 0.01 } == true, "heading at 150%")
        precondition(document.chatParts(1.5).first!.page === large && document.chatParts.first!.page !== large,
                     "each text size keeps its own layout")
        precondition(large.layout(width: 600).height > normal.layout(width: 600).height, "larger text takes more room")
        precondition(points(long.longProse(1.5)?.content).map { abs($0 - 21) < 0.01 } == true, "long replies scale too")

        precondition(TextScale.step(1, by: 1) == 1.08 && TextScale.step(1, by: -1) == 0.92 && TextScale.step(1.2, by: 0) == 1)
        precondition(TextScale.step(1.5, by: 1) == 1.5 && TextScale.step(0.85, by: -1) == 0.85, "stops at either end")
        precondition(TextScale.step(1.1, by: 1) == 1.17 && TextScale.step(1.1, by: -1) == 1.08, "an odd value joins the steps")
        precondition(TextScale.clamp(9) == 1.5 && TextScale.clamp(0) == 1 && TextScale.clamp(.nan) == 1)
        precondition(ScaledFont.headline.weight == .bold && ScaledFont.caption.size == 10 && ScaledFont.title2.size == 17)
        let mono = ScaledFont.caption.monospaced().weight(.semibold)
        precondition(mono.design == .monospaced && mono.nsFont(1.5).pointSize == 15 && mono.nsFont(1.5).isFixedPitch)

        // The window root hands the size to every view and to text without its own font.
        let probe = NSHostingView(rootView: Text("字号").scaledFont(.body).fixedSize().textScaleRoot(1.5))
        let plain = NSHostingView(rootView: Text("字号").scaledFont(.body).fixedSize().textScaleRoot(1))
        precondition(probe.fittingSize.width > plain.fittingSize.width * 1.3, "scaledFont follows the window's size")
        print("PASS: text size scales chat, long replies and fonts, in steps from 85% to 150%")
    }
}
