import SwiftUI
import MyteamCore

extension LaunchMyteam {
    @MainActor static func verifyMarkdown() {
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
        precondition(widths.count == 2 && abs(widths.reduce(0,+) - 420) < 0.1)
        precondition(ReplyTable.sizes(cells,available:100,fontSize:15).reduce(0,+) >= 128)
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
