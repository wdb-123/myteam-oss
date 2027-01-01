import SwiftUI

/// The newest reply shows in full; older long replies start as a short preview with 展开全文.
struct ChatReply: View, Equatable {
    /// A reply reads as one column, as in Claude Code: on a wide window lines stop at a comfortable
    /// length instead of running across the whole chat. Tables size to their content within it.
    static let readingWidth: CGFloat = 760
    let source: String
    let directory: String?
    var reportRun: UUID? = nil
    var branchRun: UUID? = nil
    var retryID: UUID? = nil
    var retry: (() -> Void)? = nil
    @Environment(\.textScale) private var textScale
    @State private var hovering = false
    @State private var copied = false
    var openReport: (() -> Void)? = nil
    var openBranch: (() -> Void)? = nil
    /// Older long replies start folded so history reads as a list of answers.
    var startExpanded = true
    /// One quiet line under the reply: time, tool, duration.
    var meta: String? = nil
    @State private var toggled: Bool?
    private var expanded: Bool { toggled ?? startExpanded }

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source == rhs.source && lhs.directory == rhs.directory &&
            lhs.reportRun == rhs.reportRun && lhs.branchRun == rhs.branchRun && lhs.retryID == rhs.retryID &&
            lhs.startExpanded == rhs.startExpanded && lhs.meta == rhs.meta
    }

    static func preview(_ text: String) -> String? {
        // Scan a bounded prefix, including for single-line generated reports.
        var lines = 1
        var cut: String.Index?
        for (count, index) in text.indices.enumerated() {
            if count >= 900 || lines > 18 {
                let prefix = text[..<(cut ?? index)]
                return prefix.trimmingCharacters(in: .whitespacesAndNewlines) + "…"
            }
            if text[index].isNewline { lines += 1 }
            if cut == nil && (count >= 380 || lines > 8) { cut = index }
        }
        return nil
    }

    var body: some View {
        let preview = Self.preview(source)
        VStack(alignment: .leading, spacing: 8) {
            if expanded, preview != nil, let prose = ReplyDocument.parse(source).longProse(textScale) {
                LongReplyText(text: prose)
            } else if expanded, preview != nil {
                let document = ReplyDocument.parse(source)
                let markdown = MarkdownReply(source, directory: directory)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(document.chatParts(textScale)) { part in
                        if let page = part.page {
                            ChatPageView(page: page)
                        } else {
                            markdown.blockView(document.blocks, part.id)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).tint(Palette.blue).textSelection(.enabled)
            } else {
                MarkdownReply(expanded ? source : preview ?? source, directory: directory).equatable()
                if !expanded, preview != nil {
                    Button { toggled = true } label: { Label("展开全文", systemImage: "chevron.down") }
                        .buttonStyle(.link).scaledFont(.callout)
                }
            }
            if let meta { Text(verbatim: meta).scaledFont(.caption).foregroundStyle(Palette.fine.opacity(0.8)) }
            if !source.isEmpty || retryID != nil || reportRun != nil || branchRun != nil {
                ScrollView(.horizontal) {
                    HStack(spacing: 4) {
                        if let retryID, let retry {
                            Button(action: retry) {
                                Label("重试", systemImage: "arrow.clockwise")
                            }.foregroundStyle(Palette.blue)
                                .help("将这条任务重新发给原员工")
                                .accessibilityIdentifier("retry-reply-\(retryID)")
                        }
                        Button {
                            let board = NSPasteboard.general
                            board.clearContents()
                            copied = board.setString(source, forType: .string)
                        } label: {
                            Label(copied ? "已复制" : "复制", systemImage: copied ? "checkmark" : "doc.on.doc")
                        }.help("复制完整回复")
                            .task(id: copied) {
                                guard copied else { return }
                                try? await Task.sleep(for: .seconds(1.5))
                                if !Task.isCancelled { copied = false }
                            }
                        if preview != nil {
                            Button { toggled = !expanded } label: {
                                Label(expanded ? "收起全文" : "展开全文", systemImage: expanded ? "chevron.up" : "chevron.down")
                            }.help(expanded ? "收起全文" : "展开全文")
                        }
                        if let reportRun, let openReport {
                            Button(action: openReport) {
                                Label("查看报告", systemImage: "doc.richtext")
                            }
                                .help("在文件看板中打开完整报告")
                                .accessibilityIdentifier("board-report-\(reportRun)")
                        }
                        if branchRun != nil, let openBranch {
                            Button(action: openBranch) {
                                Label("从这里开分支", systemImage: "arrow.triangle.branch")
                            }.help("从这里开分支")
                        }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(ReplyIconStyle())
                    .foregroundStyle(Palette.fine)
                    .fixedSize(horizontal: true, vertical: false)
                }
                .scrollIndicators(.hidden)
                .opacity(hovering || copied ? 1 : 0)
                .allowsHitTesting(hovering || copied)
                .animation(.easeOut(duration: 0.12), value: hovering)
            }
        }
        .frame(maxWidth: Self.readingWidth, alignment: .leading)
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ReplyIconStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.scaledFont(.system(size: 13))
            .frame(width: 26, height: 22).contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}

struct ExpandMessageButton: View {
    @Binding var expanded: Bool

    var body: some View {
        Button { expanded.toggle() } label: {
            Label(expanded ? "收起全文" : "展开全文", systemImage: expanded ? "chevron.up" : "chevron.down")
        }.buttonStyle(SoftButton())
    }
}
