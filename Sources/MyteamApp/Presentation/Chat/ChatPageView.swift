import SwiftUI

struct ChatPageView: NSViewRepresentable {
    let page: ChatPage

    func makeNSView(context: Context) -> PageCanvas { PageCanvas() }
    func updateNSView(_ view: PageCanvas, context: Context) {
        if view.page !== page { view.page = page }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: PageCanvas, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite else { return nil }
        guard width > 0 else { return .zero }
        return CGSize(width: width, height: page.layout(width: width).height)
    }
}

/// Keep the full height stable. Materialize only the visible rows and a scroll margin.
final class PageCanvas: NSView {
    override var isFlipped: Bool { true }
    private var fields = [Int: [NSView]]()
    private var spareFields: [NSTextField] = []
    private var tables = [Int: NSScrollView]()
    private var previousWidth: CGFloat = 0
    private weak var clip: NSClipView?
    var page: ChatPage? {
        didSet { clear(); needsLayout = true; needsDisplay = true }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSView.boundsDidChangeNotification, object: clip)
        clip = window == nil ? nil : enclosingScrollView?.contentView
        if let clip {
            clip.postsBoundsChangedNotifications = true
            center.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: clip)
        }
        needsLayout = true
    }

    @objc private func scrolled() { needsLayout = true }

    private func clear() {
        for view in subviews { view.removeFromSuperview() }
        tables.removeAll()
        fields.removeAll()
    }

    private final class Grid: NSView {
        override var isFlipped: Bool { true }
    }

    private func table(_ id: Int, layout: ChatPage.Layout, page: ChatPage) -> NSView {
        if let scroll = tables[id], let grid = scroll.documentView { return grid }
        let indices = page.rows.indices.filter { page.rows[$0].table == id }
        let area = layout.frames[indices.first!].union(layout.frames[indices.last!])
        let scroll = NSScrollView(frame: CGRect(x: area.minX, y: area.minY, width: max(1, bounds.width-area.minX), height: area.height))
        scroll.drawsBackground = false
        scroll.hasHorizontalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        let grid = Grid(frame: CGRect(origin: .zero, size: area.size))
        scroll.documentView = grid
        addSubview(scroll)
        tables[id] = scroll
        return grid
    }

    override func layout() {
        super.layout()
        guard let page, bounds.width > 0 else { return }
        if previousWidth != bounds.width { clear(); previousWidth = bounds.width }
        let layout = page.layout(width: bounds.width)
        let region = visibleRect.isEmpty ? NSRect.zero : visibleRect.insetBy(dx: 0, dy: -240)
        for (i, views) in fields where !region.intersects(layout.frames[i]) {
            for view in views {
                view.removeFromSuperview()
                if let field = view as? NSTextField, spareFields.count < 96 { spareFields.append(field) }
            }
            fields[i] = nil
        }
        for i in page.rows.indices {
            let frame = layout.frames[i]
            guard fields[i] == nil, region.intersects(frame) else { continue }
            let row = page.rows[i]
            if let code = row.code {
                let panel = ChatCodeView(code, frame: frame)
                addSubview(panel)
                fields[i] = [panel]
                continue
            }
            let parent: NSView
            var point = frame.origin
            if let id = row.table, frame.maxX > bounds.width {
                parent = table(id, layout: layout, page: page)
                point.x = 0
                point.y -= tables[id]!.frame.minY
            } else { parent = self }
            let widths = row.table.flatMap { layout.columns[$0] } ?? [frame.width]
            let padding: CGFloat = row.table == nil ? 0 : 10
            var starts = [CGFloat](), cursor: CGFloat = 0
            for w in widths { starts.append(cursor); cursor += w }
            fields[i] = row.cells.enumerated().map { col, text in
                let field = spareFields.popLast() ?? NSTextField(wrappingLabelWithString: "")
                field.isSelectable = true
                field.allowsEditingTextAttributes = true
                field.attributedStringValue = text
                let start = col < starts.count ? starts[col] : cursor, width = col < widths.count ? widths[col] : 0
                let inset = row.table == nil ? 0 : ChatPage.cellPadding
                field.frame = CGRect(x: point.x + start + padding, y: point.y + inset,
                                     width: max(1, width - padding * 2), height: frame.height - inset * 2)
                parent.addSubview(field)
                return field
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let page, bounds.width > 0 else { return }
        let layout = page.layout(width: bounds.width)
        let line = NSColor(Palette.ink.opacity(0.12)), heading = NSColor(Palette.ink.opacity(0.3)), bar = NSColor(Palette.ink.opacity(0.18))
        for i in page.rows.indices where dirtyRect.intersects(layout.frames[i]) {
            let frame = layout.frames[i]
            let row = page.rows[i]
            if row.divider { (row.header ? heading : row.table != nil ? line : bar).setFill(); NSRect(x: frame.minX, y: frame.maxY - 1, width: frame.width, height: 1).fill() }
            if row.quote { bar.setFill(); NSRect(x: frame.minX - 18, y: frame.minY, width: 3, height: frame.height).fill() }
        }
    }
}
