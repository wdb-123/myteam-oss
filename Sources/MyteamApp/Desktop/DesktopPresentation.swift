import AppKit
import Observation

/// Window-local presentation. Never change the user's focus or sidebar preferences.
@MainActor @Observable final class DesktopPresentation {
    private(set) var active = false
    @ObservationIgnored private weak var window: NSWindow?
    @ObservationIgnored private var ownsFullScreen = false
    @ObservationIgnored private var escapeMonitor: Any?

    func enter(_ window: NSWindow, session: DesktopSession) {
        guard !active, session.frame != nil else { return }
        self.window = window
        active = true
        ownsFullScreen = !window.styleMask.contains(.fullScreen)
        escapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self, weak session] event in
            guard let self, let session, let host = self.window, event.window === host,
                  host.attachedSheet == nil, event.keyCode == 53 else { return event }
            if !event.isARepeat {
                self.escape(session)
            }
            return nil
        }
        if ownsFullScreen { window.toggleFullScreen(nil) }
    }

    func escape(_ session: DesktopSession) {
        guard active else { return }
        if session.control { session.releaseControl() } else { exit() }
    }

    func didExit(_ sender: NSWindow?) {
        guard let sender, sender === window else { return }
        ownsFullScreen = false
        exit()
    }

    func exit() {
        guard active else { return }
        active = false
        if let escapeMonitor { NSEvent.removeMonitor(escapeMonitor) }
        escapeMonitor = nil
        let host = window
        window = nil
        let restore = ownsFullScreen
        ownsFullScreen = false
        if restore, let host, host.styleMask.contains(.fullScreen) { host.toggleFullScreen(nil) }
    }
}
