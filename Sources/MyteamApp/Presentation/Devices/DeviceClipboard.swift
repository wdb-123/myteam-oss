import AppKit

enum DeviceClipboard {
    /// Clipboard managers skip what is marked like this, and it is gone after a minute.
    @MainActor static func copy(_ secret: String) {
        let board = NSPasteboard.general
        board.clearContents()
        board.setString(secret, forType: .string)
        board.setString("", forType: NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType"))
        let count = board.changeCount
        Task { try? await Task.sleep(for: .seconds(60)); if board.changeCount == count { board.clearContents() } }
    }
}
