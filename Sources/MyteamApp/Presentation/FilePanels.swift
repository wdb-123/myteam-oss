import AppKit
import Foundation
import MyteamCore

extension DemoStore {
    func pickSkill() {
        let panel = NSOpenPanel()
        panel.message = "选择 Myteam 导出的能力文件。看过内容并同意后才会启用。"
        panel.allowedContentTypes = [.plainText, .init(filenameExtension: "md") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try skills.preview(url, team: workspace)
        } catch { warning = "没有导入：\(error.localizedDescription)" }
    }

    func exportSkill(_ version: CapabilityVersion) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "\(CapabilityRequest(question: version.text)?.name.replacingOccurrences(of: "/", with: "-") ?? "能力").md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { try version.text.write(to: url, atomically: true, encoding: .utf8) } catch { warning = error.localizedDescription }
    }

    func export(_ file: Artifact) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = file.filename
        if panel.runModal() == .OK, let url = panel.url {
            do { try file.body.write(to: url, atomically: true, encoding: .utf8) }
            catch { warning = error.localizedDescription }
        }
    }

    func backup() {
        guard hasStorage, !locked else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Myteam-\(Int(Date().timeIntervalSince1970)).sqlite3"
        panel.message = "备份包含经营数据、目标、员工、消息、附件、报告及目录，以及共享会话库里保存的会话原文，均为明文。请使用新文件名，保存在可信位置。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        backup(to: url)
    }

    func packEverything() {
        guard hasStorage, !locked, moving == nil else { return }
        guard !running else { warning = "还有成员在工作，请等任务结束后再打包，避免带走改到一半的文件。"; return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Myteam-\(Date().formatted(.iso8601.year().month().day())).\(Migration.fileExtension)"
        panel.message = "带走项目文件、团队、共享记忆、三个工具的对话、设备卡片、宣发素材和每日任务的结果。内容未加密，请存到可信的位置。设备密码是加密的，到新电脑要用恢复码打开。不含 AI 账号和平台授权。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        packEverything(to: url)
    }

    func unpackEverything() {
        guard usesLocalFile, !running, moving == nil else { return }
        let picker = NSOpenPanel()
        picker.message = "选择 Myteam 迁移包"
        picker.prompt = "选择"
        guard picker.runModal() == .OK, let package = picker.url else { return }
        let place = NSOpenPanel()
        (place.canChooseFiles, place.canChooseDirectories, place.canCreateDirectories) = (false, true, true)
        place.message = "项目放到哪个文件夹？不会覆盖已有文件。恢复后会换成包里的团队，现在的团队会另存一份。"
        place.prompt = "恢复到这里"
        guard place.runModal() == .OK, let folder = place.url else { return }
        unpackEverything(package, into: folder)
    }
}
