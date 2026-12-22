import MyteamMigration
import Foundation
import MyteamCore

extension DemoStore {
    var moving: String? { transfer.moving }
    var restored: Bool { transfer.restored }

    func backup(to url: URL) {
        guard hasStorage, save() else { return }
        Task { @MainActor in
            await waitForSaves()
            guard !locked else { return }
            do {
                try transfer.backup(to: url)
                warning = "数据库备份已保存至 \(url.path)"
            } catch { warning = error.localizedDescription }
        }
    }

    func packEverything(to url: URL) {
        guard hasStorage, moving == nil, !running, save() else { return }
        Task { @MainActor in
            await waitForSaves()
            guard !locked, moving == nil else { return }
            guard !running else { warning = "还有成员在工作，请等任务结束后再打包，避免带走改到一半的文件。"; return }
            do {
                let (result, vault) = try await transfer.pack(to: url, workspace: workspace, business: business, directTurns: directTurns)
                warning = ["已打包 \(result.projects) 个项目、\(result.files) 个文件和 \(result.conversations) 轮直接对话" + result.extras + "。",
                    vault ? "设备密码也带上了，是加密的。请先在「公司信息 → 设备运维 → 更多」里存好恢复码，没有它在新电脑上打不开。" : "",
                    result.exposed.isEmpty ? "" : "注意：\(result.exposed.joined(separator: "、")) 的设备卡片里写了密码，包里是明文。",
                    result.missingMedia.isEmpty ? "" : "\(result.missingMedia.count) 个宣发素材的原文件已经不在，没有带上：\(result.missingMedia.prefix(5).joined(separator: "、"))。",
                    (result.notIncluded.isEmpty ? "" : "以下内容被项目的 Git 设置忽略，没有带上，需要的话请自己复制：\(result.notIncluded.prefix(8).joined(separator: "、"))\(result.notIncluded.count > 8 ? " 等 \(result.notIncluded.count) 项" : "")。")].filter { !$0.isEmpty }.joined(separator: "\n\n")
            } catch { warning = "打包没有完成：\(error.localizedDescription)" }
        }
    }

    func unpackEverything(_ package: URL, into folder: URL) {
        guard usesLocalFile, !locked, !running, moving == nil else { return }
        Task { @MainActor in
            guard !locked, !running, moving == nil else { return }
            do {
                let result = try await transfer.restore(package, into: folder)
                warning = "已恢复 \(result.projects) 个项目和 \(result.conversations) 轮直接对话\(result.extras)。请退出并重新打开 Myteam，然后：\n\n1. 登录要用的 AI 工具\n2. 有设备密码的，到「公司信息 → 设备运维」输入恢复码\n3. 用到自动发布的，重新连接平台账号"
            } catch { warning = "恢复没有完成，现在的团队没有变化：\(error.localizedDescription)" }
        }
    }

    /// A new account cannot always continue sessions the old one started.
    func reconnectTools() {
        guard canEditTeam, !running else { return }
        do { try commit { $0.projects.reconnect() } }
        catch { warning = error.localizedDescription; return }
        warning = "好了。每位成员下次接任务时，会把之前的对话和共享记忆完整带给新账号。"
    }
}

private extension Migration.Summary {
    var extras: String { [(devices, "张设备卡片"), (media, "个宣发素材"), (reports, "份每日任务结果")].filter { $0.0 > 0 }.map { "、\($0.0) \($0.1)" }.joined() }
}
