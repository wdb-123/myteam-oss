import SwiftUI

/// Show the complete reply first. Only a manual collapse uses the short preview.
struct ChatReply: View, Equatable {
    /// A reply reads as one column, as in Claude Code: on a wide window lines stop at a comfortable
    /// length instead of running across the whole chat. Tables size to their content within it.
    static let readingWidth: CGFloat = 760
    let source: String
    let directory: String?
    var reportRun: UUID? = nil
    var branchRun: UUID? = nil
    var openReport: (() -> Void)? = nil
    var openBranch: (() -> Void)? = nil
    @State private var expanded = true

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.source == rhs.source && lhs.directory == rhs.directory &&
            lhs.reportRun == rhs.reportRun && lhs.branchRun == rhs.branchRun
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
            if expanded, preview != nil, let prose = ReplyDocument.parse(source).longProse {
                LongReplyText(text: prose)
            } else if expanded, preview != nil {
                let document = ReplyDocument.parse(source)
                let markdown = MarkdownReply(source, directory: directory)
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(document.chatParts) { part in
                        if let page = part.page {
                            ChatPageView(page: page)
                        } else {
                            markdown.blockView(document.blocks, part.id)
                        }
                    }
                }.frame(maxWidth: .infinity, alignment: .leading).tint(Palette.blue).textSelection(.enabled)
            } else {
                MarkdownReply(expanded ? source : preview ?? source, directory: directory).equatable()
            }
            if preview != nil || reportRun != nil || branchRun != nil {
                ScrollView(.horizontal) {
                    HStack(spacing: 12) {
                        if preview != nil { ExpandMessageButton(expanded: $expanded) }
                        if let reportRun, let openReport {
                            Button(action: openReport) {
                                Label("查看报告", systemImage: "doc.richtext")
                            }.buttonStyle(.link).foregroundStyle(Palette.fine)
                                .help("在文件看板中打开完整报告")
                                .accessibilityIdentifier("board-report-\(reportRun)")
                        }
                        if branchRun != nil, let openBranch {
                            Button(action: openBranch) {
                                Label("从这里开分支", systemImage: "arrow.triangle.branch")
                            }.buttonStyle(.link).foregroundStyle(Palette.fine)
                        }
                    }.fixedSize(horizontal: true, vertical: false)
                }.scrollIndicators(.hidden)
            }
        }
        .frame(maxWidth: Self.readingWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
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
