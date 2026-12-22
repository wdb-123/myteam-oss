import Foundation

/// Account state stays with the corresponding provider. Neither CLI output nor credentials
/// are copied into conversations, campaign records, or preferences.
private func runConnector(_ binary: URL, args: [String], folder: URL, timeout: Int = 150) async throws {
    let process = Process()
    process.executableURL = binary
    process.arguments = args
    process.currentDirectoryURL = folder
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    defer { if process.isRunning { process.terminate() } }
    for _ in 0..<(timeout * 4) {
        if !process.isRunning {
            guard process.terminationStatus == 0 else {
                throw ClientError("授权未完成。请检查 Codex 版本、Mac 钥匙串和浏览器授权。")
            }
            return
        }
        try await Task.sleep(for:.milliseconds(250))
    }
    throw ClientError("等待平台超时。请先核对平台状态，不要重复提交。")
}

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

public enum AiToEarn {
    public enum Site: String, CaseIterable, Sendable {
        case china = "中国站", global = "国际站"
        public var home: URL { URL(string: self == .china ? "https://aitoearn.cn" : "https://aitoearn.ai")! }
        public var endpoint: String { home.absoluteString + "/api/ai/agent/mcp" }
        public var server: String { self == .china ? "aitoearn-cn" : "aitoearn" }
        public var options: [String] {
            let key = "mcp_servers." + server
            return ["-c", "mcp_oauth_credentials_store=\"keyring\"", "-c", key + ".url=\"\(endpoint)\"", "-c", key + ".enabled=true",
                    "-c", key + ".enabled_tools=[\"list_channel_platforms\",\"list_channel_accounts\",\"list_channel_publish_records\"]"]
        }
    }
    public enum Query: String, CaseIterable, Sendable {
        case platforms = "list_channel_platforms", accounts = "list_channel_accounts", records = "list_channel_publish_records"
        public var title: String {
            switch self {
            case .platforms: "可用渠道"
            case .accounts: "绑定账号"
            case .records: "发布记录"
            }
        }
    }
    public static func authorize(_ site: Site) async throws {
        guard let cli = Engine.codex.installed else { throw ClientError("未找到 Codex CLI。") }
        try await runConnector(cli,args:site.options + ["mcp","login",site.server],
                               folder:FileManager.default.homeDirectoryForCurrentUser,timeout:240)
    }

    public static func read(_ site: Site, _ query: Query) async throws -> String {
        let rpc = try HistoryRPC(options:site.options)
        defer { rpc.close() }
        try rpc.initialize()
        // Temporary thread, no model turn. Never send the campaign to the MCP server.
        let response = try rpc.request("thread/start",["ephemeral":true,"sandbox":"read-only","approvalPolicy":"never"])
        guard let thread = response["thread"] as? [String:Any], let id = thread["id"] as? String else {
            throw ClientError("无法启动临时连接，请更新 Codex。")
        }
        let params = ["threadId":id,"serverName":site.server]
        let listed = try rpc.request("mcpServerStatus/list",params)
        guard let servers = listed["data"] as? [[String:Any]],
              let server = servers.first(where: { $0["name"] as? String == site.server }),
              server["httpUrl"] as? String == site.endpoint else { throw ClientError("无法核对 AiToEarn 站点，请检查 Codex 版本和连接。") }
        guard server["authStatus"] as? String == "oAuth" else { throw ClientError("请先授权 AiToEarn " + site.rawValue + "。") }
        guard let tools = server["tools"] as? [String:Any], tools[query.rawValue] != nil else { throw ClientError("本站未提供该查询，或连接尚未就绪。") }
        let result = try rpc.request("mcpServer/tool/call",["threadId":id,"server":site.server,"tool":query.rawValue,"arguments":[String:String]()])
        let blocks = result["content"] as? [[String:Any]] ?? []
        let text = blocks.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined(separator:"\n")
        guard result["isError"] as? Bool != true, !text.isEmpty else { throw ClientError("本次查询没有有效结果，请检查账号权限。") }
        return String(text.prefix(24000)) + (text.count > 24000 ? "\n…内容较长，请到站点查看完整结果。" : "")
    }
}
