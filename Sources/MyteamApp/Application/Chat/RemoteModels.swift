import Foundation
import MyteamCore

extension DemoStore {
    var teamModel: RemotePacket.TeamModel {
        let team = workspace
        let members = team.active
        let states = members.compactMap { team.roles[$0] }
        let choices = Set(states.map(\.nextModel))
        let choice = choices.count == 1 ? choices.first : nil
        var version = Hasher()
        for role in members {
            version.combine(role.id)
            version.combine(team.roles[role]?.nextModel)
        }
        let label = choice?.label ?? (members.isEmpty ? "暂无在岗员工" : "分别使用 \(choices.count) 种模型设置")
        return .init(count: members.count, engine: choice?.engine.rawValue, modelID: choice?.id,
                     label: label, pending: states.filter(\.switchingModel).count, revision: String(version.finalize()))
    }

    func switchFromPhone(_ packet: RemotePacket) async throws -> RemotePacket {
        guard packet.teamModel?.revision == teamModel.revision else { throw ClientError("团队设置已变化，请按最新列表重新选择。") }
        guard let choice = try phoneChoice(packet) else { throw ClientError("请先选择模型。") }
        let message = try employees.applyTeamModel(choice)
        await waitForSaves()
        guard !locked, savingError == nil else { throw ClientError(savingError ?? "Mac 保存失败。") }
        var reply = RemotePacket("teamModel", id: packet.id, text: message)
        reply.teamModel = teamModel
        return reply
    }

    // Reuse the Mac's own catalog and quota snapshots. Never send account credentials.
    func phoneProviders() -> [RemotePacket.Provider] {
        guard live, !locked else { return [] }
        let now = Date()
        func stamp(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }
        return Engine.allCases.map { engine in
            let health = health(engine)
            var provider = RemotePacket.Provider(id: engine.rawValue, name: engine.displayName,
                status: health.label, enabled: health.usable && status[engine] == "已登录" && models.errors[engine] != "未安装")
            provider.options = (models.rows[engine] ?? []).filter { engine != .claude || $0.id != "default" }
                .map { .init($0.id, String($0.name.prefix(80))) }
            if engine == .codex, let quota {
                let old = codexQuotaError != nil || quota.outdated(at: now) || health == .previous
                provider.updated = (old ? "上次读数 " : "更新于 ") + stamp(quota.checked)
                provider.balances = quota.windows.map { window in
                    let reset = window.resetsAt.map { "  ·  " + stamp(Date(timeIntervalSince1970: $0)) + " 恢复" } ?? ""
                    return "\(window.label)额度  剩 \(window.remaining)" + reset
                }
            } else if let report = balances.reports[engine] {
                provider.updated = (report.outdated(at: now) || balances.errors[engine] != nil ? "上次读数 " : "更新于 ") + stamp(report.observed)
                provider.balances = report.meters.filter { ($0.reset ?? .distantFuture) > now }.map { meter in
                    let reset = meter.reset.map { "  ·  " + stamp($0) + " 重置" } ?? ""
                    return "\(meter.name)  剩 \(meter.label)" + reset
                }
            }
            return provider
        }
    }

    func phoneChoice(_ packet: RemotePacket) throws -> ModelChoice? {
        guard packet.engine != nil || packet.modelID != nil else { return nil }
        guard let engine = packet.engine.flatMap(Engine.init(rawValue:)),
              status[engine] == "已登录", models.errors[engine] != "未安装" else {
            throw ClientError("所选工具尚未登录，请刷新模型或跟随员工设置。")
        }
        if let id = packet.modelID, models.rows[engine]?.contains(where: { $0.id == id }) != true {
            throw ClientError("Mac 上的模型列表有变化，请重新选择。")
        }
        return ModelChoice(engine: engine, id: packet.modelID)
    }
}
