import Foundation

public enum SocialUpload {
    public static let root = URL.applicationSupportDirectory.appendingPathComponent("Myteam/Connectors/sau-ea113097")
    private static let cli = root.appendingPathComponent("venv/bin/sau")
    private static let folder = root.appendingPathComponent("source")
    public static var installed: Bool {
        FileManager.default.isExecutableFile(atPath: cli.path) &&
        FileManager.default.fileExists(atPath: root.appendingPathComponent("ready").path)
    }

    public static func accountArgs(_ outlet: Outlet, alias: String, login: Bool) throws -> [String] {
        guard let name = outlet.sauName, ChannelPlan.validAlias(alias) else {
            throw ClientError("账号代号限 1–32 位英文、数字、下划线或短横线，不能以短横线开头。")
        }
        return [name, login ? "login" : "check", "--account", alias] +
            (login ? ["--headed"] : [])
    }

    public static func aliases(for outlet: Outlet) -> [String] {
        guard let name = outlet.sauName else { return [] }
        return ChannelVault.accounts(name)
    }

    private static var cookies: URL { folder.appendingPathComponent("cookies") }
    public static func legacyAliases(for outlet: Outlet) -> [String] {
        guard let name = outlet.sauName else { return [] }
        let files = (try? FileManager.default.contentsOfDirectory(atPath:cookies.path)) ?? []
        let prefix = name + "_"
        return files.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }
            .map { String($0.dropFirst(prefix.count).dropLast(5)) }.filter(ChannelPlan.validAlias).sorted()
    }

    /// No overwrites on collision. Only retire the unchanged file after byte-for-byte readback.
    @discardableResult public static func migrate() throws -> Int {
        var count = 0
        for outlet in [Outlet.rednote, .wechat] {
            guard let name = outlet.sauName else { continue }
            for alias in legacyAliases(for:outlet) {
                let url = cookies.appendingPathComponent("\(name)_\(alias).json")
                let values = try url.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey])
                guard values.isRegularFile == true, values.isSymbolicLink != true else { throw ClientError("旧会话文件类型异常，未迁移。") }
                let original = try Data(contentsOf:url)
                guard ChannelSession.valid(original) else { throw ClientError("旧会话格式无效，已保留原文件。") }
                if !aliases(for:outlet).contains(alias) { try ChannelVault.save(original,name,alias) }
                guard try ChannelVault.read(name,alias) == original, try Data(contentsOf:url) == original else {
                    throw ClientError("已有不同的钥匙串记录或旧会话已变化，已保留原文件。")
                }
                try FileManager.default.removeItem(at:url)
                count += 1
            }
        }
        return count
    }

    public static func forget(_ outlet: Outlet, alias: String) throws {
        guard let name = outlet.sauName else { throw ClientError("请选择本机扫码账号。") }
        try ChannelVault.remove(name,alias)
    }

    public static func connect(_ outlet: Outlet, alias: String, login: Bool) async throws {
        guard installed else { throw ClientError("请先安装 Social Auto Upload。") }
        let args = try accountArgs(outlet,alias:alias,login:login)
        if legacyAliases(for:outlet).contains(alias) { throw ClientError("请先迁移旧会话到钥匙串。") }
        if login {
            let data = try await ChannelSession.run(args,state:nil,timeout:620)
            guard ChannelSession.valid(data) else { throw ClientError("未收到有效会话，原钥匙串记录未改动。") }
            try Task.checkCancellation()
            try ChannelVault.save(data,args[0],alias,replace:true)
        } else {
            _ = try await ChannelSession.run(args,state:ChannelVault.read(args[0],alias),timeout:70)
        }
    }

    public static func draftArgs(_ plan: ChannelPlan, file: URL) throws -> [String] {
        try plan.validate()
        guard plan.route == .local, file.isFileURL else { throw ClientError("请选择本地稿件。") }
        switch plan.outlet {
        case .wechat where file.pathExtension.lowercased() == "mp4":
            return ["tencent","upload-video","--account",plan.account,"--file",file.path,
                    "--title=" + plan.title,"--desc=" + plan.body,"--draft","--headed"]
        default: throw ClientError("该平台或文件不支持预填。")
        }
    }

    public static func prepare(_ plan: ChannelPlan, film: URL?) async throws {
        guard installed, plan.route == .local else { throw ClientError("本机连接器尚未就绪。") }
        try plan.validate()
        guard let name = plan.outlet.sauName else { throw ClientError("该平台不支持本机会话。") }
        let state = try ChannelVault.read(name,plan.account)
        if plan.outlet == .rednote {
            _ = try await ChannelSession.run(["open-note"],state:state,timeout:30)
            return
        }
        guard let film else { throw ClientError("找不到成片。") }
        let updated = try await ChannelSession.run(draftArgs(plan,file:film),state:state,timeout:600)
        if ChannelSession.valid(updated), try ChannelVault.read(name,plan.account) == state {
            try ChannelVault.save(updated,name,plan.account,replace:true)
        }
    }
}
