// Freefall v0.3.0, 8fc22dd0255aebf05d1aa777dd2920ebdcdd472a. MIT license in Resources/Freefall-LICENSE.txt.
// Only input and accessibility are linked. Protocol constants and types extracted from FreefallCore.
import Foundation

/// One OS input event. Pure value, so dry-run, tests and live backends see
/// exactly the same plan. Mirrors `act/events.py`.
public struct OSEvent: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case mouseMove = "mouse_move", mouseDown = "mouse_down", mouseUp = "mouse_up", mouseDrag = "mouse_drag"
        case keyDown = "key_down", keyUp = "key_up", scroll, unicode, sleep
    }

    public var kind: Kind
    public var x: Double?
    public var y: Double?
    public var button: MouseButton = .left
    public var clickState: Int = 1
    public var keyCode: UInt16?
    public var key: String?
    public var flags: UInt64 = 0
    public var text: String?
    public var dx: Int = 0
    public var dy: Int = 0
    public var ms: Int = 0

    public init(_ kind: Kind, x: Double? = nil, y: Double? = nil, button: MouseButton = .left, clickState: Int = 1,
                key: String? = nil, flags: UInt64 = 0, text: String? = nil, dx: Int = 0, dy: Int = 0, ms: Int = 0)
    {
        self.kind = kind
        self.x = x
        self.y = y
        self.button = button
        self.clickState = clickState
        self.key = key
        self.keyCode = key.flatMap { Keys.codes[$0] }
        self.flags = flags
        self.text = text
        self.dx = dx
        self.dy = dy
        self.ms = ms
    }

    public var describe: String {
        let fl = flags != 0 ? " flags=0x\(String(flags, radix: 16))" : ""
        switch kind {
        case .mouseMove, .mouseDown, .mouseUp, .mouseDrag:
            let at = (x != nil && y != nil) ? String(format: "%.1f,%.1f", x!, y!) : "cursor"
            let btn = kind == .mouseMove ? "" : " \(button.rawValue)"
            let n = (kind == .mouseDown || kind == .mouseUp) && clickState > 1 ? " n=\(clickState)" : ""
            return "\(kind.rawValue)(\(at))\(btn)\(n)\(fl)"
        case .keyDown, .keyUp:
            return "\(kind.rawValue)(\(key ?? "?")=0x\(String(format: "%02x", keyCode ?? 0)))\(fl)"
        case .scroll:
            return String(format: "scroll(%.1f,%.1f dx=%d dy=%d)", x ?? 0, y ?? 0, dx, dy)
        case .unicode:
            let t = text ?? ""
            return "unicode(\"\(t.prefix(40))\(t.count > 40 ? "..." : "")\")"
        case .sleep:
            return "sleep(\(ms)ms)"
        }
    }
}
public enum MouseButton: String, Codable, Sendable { case left, right, middle }
enum Freefall {
    public static let eventTag: Int64 = 0x05C7_D1FE
}
enum AXSearch {
    public static func isSecure(role: String, subrole: String) -> Bool {
        role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }
}
