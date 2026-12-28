import Foundation
import MyteamCore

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

package enum AiToEarn {
    package enum Site: String, CaseIterable, Sendable {
        case china = "中国站", global = "国际站"
        package var home: URL { URL(string: self == .china ? "https://aitoearn.cn" : "https://aitoearn.ai")! }
        package var endpoint: String { home.absoluteString + "/api/ai/agent/mcp" }
        package var server: String { self == .china ? "aitoearn-cn" : "aitoearn" }
        package var options: [String] {
            let key = "mcp_servers." + server
            return ["-c", "mcp_oauth_credentials_store=\"keyring\"", "-c", key + ".url=\"\(endpoint)\"", "-c", key + ".enabled=true",
                    "-c", key + ".enabled_tools=[\"list_channel_platforms\",\"list_channel_accounts\",\"list_channel_publish_records\"]"]
        }
    }
    package enum Query: String, CaseIterable, Sendable {
        case platforms = "list_channel_platforms", accounts = "list_channel_accounts", records = "list_channel_publish_records"
        package var title: String {
            switch self {
            case .platforms: "可用渠道"
            case .accounts: "绑定账号"
            case .records: "发布记录"
            }
        }
    }
    package static func authorize(_ site: Site) async throws {
        guard let cli = Engine.codex.installed else { throw ClientError("未找到 Codex CLI。") }
        try await runConnector(cli,args:site.options + ["mcp","login",site.server],
                               folder:FileManager.default.homeDirectoryForCurrentUser,timeout:240)
    }

    package static func read(_ site: Site, _ query: Query) async throws -> String {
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
