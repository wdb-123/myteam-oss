import MyteamAccounts
import MyteamPublishing
import Foundation
import MyteamCore

extension StudioSession {
    var overseas: OverseasSession { accounts.overseas }
    var destinations: [Outlet:String] { accounts.destinations }

    func refreshAccountInventory() async {
        guard store.usesLocalFile else { return }
        await accounts.refreshInventory()
    }

    func reset(_ provider: Publisher) {
        accounts.reset(provider)
        selection.reset(provider)
    }

    func removeAuthorization(_ provider: Publisher) {
        run("移除本机授权…") { [self] in
            try await accounts.remove(provider)
            selection.reset(provider)
            status = "已移除，平台端授权请到平台撤销。"
        }
    }

    func connect(_ p: Publisher, new: Bool) {
        run("读取账号…") { [self] in
            let entry = try new ? PublishingAccount(profile: profile, secret: key) : nil
            let count = try await accounts.connect(p, new: entry)
            selection.reset(p)
            key = ""
            profile = ""
            status = p == .douyin ? "已载入抖音授权，实际权限以提交回执为准。" : "已读取 \(count) 个可选账号。"
        }
    }

    func loadDomestic() {
        run("读取已保存的代发账号…") { [self] in
            for provider in Publisher.allCases where provider != .overseas { selection.reset(provider) }
            let unavailable = await accounts.reloadDomestic()
            status = "可选账号 \(destinations.count) 个" + (unavailable.isEmpty ? "" : " · 请检查 " + unavailable.joined(separator:"、"))
        }
    }
}
