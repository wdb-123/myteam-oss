import AppKit
import MyteamCore

extension AppStore {
    func chooseDirectory(_ role: Role) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.message = "此项目及其子目录将授权全员读写，切换 AI 无需重复确认。"
        panel.prompt = "绑定到 \(role.title)"
        if panel.runModal() == .OK, let url = panel.url?.resolvingSymlinksInPath() {
            bind(role, directory: url)
        }
    }

    func openCursor(_ assignment: Assignment) {
        guard let path = workspace.roles[assignment.role]?.directory,
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.todesktop.230313mzl4w4u92") ??
                (FileManager.default.fileExists(atPath: "/Applications/Cursor.app") ? URL(fileURLWithPath: "/Applications/Cursor.app") : nil)
        else { warning = "找不到 Cursor 或项目目录。"; return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(assignment.instruction, forType: .string)
        NSWorkspace.shared.open([URL(fileURLWithPath: path)], withApplicationAt: app, configuration: .init()) { _, error in
            if let error { Task { @MainActor in self.warning = error.localizedDescription } }
        }
        plan = nil
    }

    func openReport(_ path: String) {
        guard FileManager.default.fileExists(atPath: path) else { warning = "找不到这个文件，可能已移动或删除：\(path)"; return }
        NSWorkspace.shared.open(URL(fileURLWithPath: path))
    }
}
