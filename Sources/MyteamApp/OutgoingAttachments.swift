import SwiftUI
import MyteamCore

/// The thumbnail has the same footprint while loading, after a cache hit and on failure.
struct OutgoingPhotoGrid: Layout {
    static let edge: CGFloat = 96
    static let gap: CGFloat = 8

    static func frames(count: Int, width: CGFloat) -> [CGRect] {
        guard count > 0 else { return [] }
        let side = min(edge, max(0, width))
        let stride = side + gap
        let columns = max(1, Int(min(CGFloat(count), (max(0, width) + gap) / stride)))
        return (0..<count).map { index in
            let row = index / columns
            let used = min(columns, count - row * columns)
            let column = columns - used + index % columns
            return CGRect(x: CGFloat(column) * stride, y: CGFloat(row) * stride, width: side, height: side)
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let last = Self.frames(count: subviews.count, width: proposal.width ?? .infinity).last else { return .zero }
        return CGSize(width: last.maxX, height: last.maxY)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, Self.frames(count: subviews.count, width: bounds.width)) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                       proposal: ProposedViewSize(frame.size))
        }
    }
}

struct OutgoingAttachments: View {
    let files: [ChatAttachment]
    let store: DemoStore
    let focusInput: () -> Void

    var body: some View {
        VStack(alignment: .trailing, spacing: 8) {
            let photos = files.filter { $0.image && !$0.video }
            if !photos.isEmpty {
                OutgoingPhotoGrid {
                    ForEach(photos) { item in
                        ReplyPicture(attachment: item, store: store) { reuse(item) }
                    }
                }
            }
            ForEach(files.filter { !$0.image || $0.video }) { item in
                if item.video {
                    ReplyMovie(source: .attachment(item, store), title: item.label, reuse: { reuse(item) })
                } else {
                    Button { reuse(item) } label: { Label(item.label, systemImage: "doc.text") }
                        .buttonStyle(.link).help("重新添加到草稿").disabled(store.attachments.contains(item))
                }
            }
        }
    }

    private func reuse(_ item: ChatAttachment) {
        store.updateFiles(store.attachments + [item])
        focusInput()
    }
}
