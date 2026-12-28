import SwiftUI

/// The scroll view proposes the reading column width. Only long messages use the entire allowance.
struct OutgoingColumn: Layout {
    static func limit(_ width: CGFloat) -> CGFloat {
        min(660, max(width * 0.75, min(width * 0.86, 390)))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 880
        let size = subviews.first?.sizeThatFits(.init(width: Self.limit(width), height: nil))
        return CGSize(width: width, height: size?.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.maxX, y: bounds.minY), anchor: .topTrailing,
                              proposal: .init(width: Self.limit(bounds.width), height: nil))
    }
}

struct OutgoingMessage: View {
    let text: String
    var sentAt: Date?
    var previewLimit: Int?
    var attachments: OutgoingAttachments?
    @State private var hovering = false
    @State private var copied = false
    @State private var expanded = false

    var body: some View {
        OutgoingColumn {
            VStack(alignment: .trailing, spacing: 4) {
                if let attachments { attachments.padding(.bottom, 6) }
                let folded = previewLimit == nil ? ChatReply.preview(text) : nil
                let preview = previewLimit.map { String(text.prefix($0)) } ?? (expanded ? text : folded ?? text)
                Text(verbatim: previewLimit != nil && preview != text ? preview + "…（仅预览开头，复制可获取全文）" : preview)
                    .font(.system(size: 15)).lineSpacing(4)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    .padding(.horizontal, 18).padding(.vertical, 15)
                    .background(Palette.tan.opacity(0.75), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
                    .accessibilityLabel(Text("我发送的消息，\(preview)"))
                    .accessibilityAction(named: "复制消息") { copyText() }
                HStack(spacing: 6) {
                    if let sentAt {
                        Text(sentAt.formatted(date: Calendar.current.isDateInToday(sentAt) ? .omitted : .abbreviated, time: .shortened))
                            .opacity(hovering || copied ? 1 : 0)
                    }
                    Button(action: copyText) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .frame(width: 22, height: 20).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain).help(copied ? "已复制" : "复制消息")
                    .accessibilityLabel(copied ? "已复制" : "复制我的消息")
                    .opacity(hovering || copied ? 1 : 0)
                    .task(id: copied) {
                        guard copied else { return }
                        try? await Task.sleep(for: .seconds(1.5))
                        if !Task.isCancelled { copied = false }
                    }
                    if folded != nil { ExpandMessageButton(expanded: $expanded) }
                }.font(.caption).foregroundStyle(Palette.fine).padding(.trailing, 4)
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
        }.padding(.top, 4)
    }

    private func copyText() {
        let board = NSPasteboard.general
        board.clearContents()
        copied = board.setString(text, forType: .string)
    }
}
