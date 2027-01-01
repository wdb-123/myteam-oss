import Foundation
import MyteamCore

/// A page by the MCP Apps rules, which both tools use: a tool names a `ui://` resource, and the server returns its HTML.
/// Opening the page calls that tool, so only tools that need no input and do not destroy anything become pages.
package struct PluginView: Codable, Equatable, Sendable, Identifiable {
    package let server: String, tool: String, uri: String, title: String
    package var id: String { server + "/" + tool }

    package static let type = "text/html;profile=mcp-app"

    init?(tool item: [String: Any], server: String) {
        let meta = item["_meta"] as? [String: Any], ui = meta?["ui"] as? [String: Any], hints = item["annotations"] as? [String: Any]
        // The flat key is the older spelling.
        guard let name = item.text("name"), let uri = ui?.text("resourceUri") ?? meta?.text("ui/resourceUri"), uri.hasPrefix("ui://") else { return nil }
        let required = (item["inputSchema"] as? [String: Any])?["required"] as? [Any] ?? []
        guard required.isEmpty, hints?["destructiveHint"] as? Bool != true, (ui?["visibility"] as? [String])?.contains("model") != false else { return nil }
        (self.server, self.tool, self.uri) = (server, name, uri)
        title = PluginPackage.line(item.text("title") ?? hints?.text("title") ?? name, max: 30)
    }

    /// What `resources/read` returned, with the rules the page runs under.
    package struct Document: Equatable, Sendable {
        package let html: Data, rules: String
    }

    /// `online`: the user allowed the network. Without it the hosts a page asks for stay closed.
    package func document(_ reply: Data, online: Bool) throws -> Document {
        let contents = (try? JSONSerialization.jsonObject(with: reply) as? [String: Any])?["contents"] as? [[String: Any]] ?? []
        guard let item = contents.first(where: { $0.text("uri") == uri }) ?? contents.first else { throw ClientError("插件没有返回页面「\(title)」。") }
        let type = (item.text("mimeType") ?? "").lowercased().filter { $0 != " " }
        guard type == Self.type else { throw ClientError("页面「\(title)」的类型不是 \(Self.type)。") }
        guard let html = item.text("text").map({ Data($0.utf8) }) ?? item.text("blob").flatMap({ Data(base64Encoded: $0) }), html.count <= 8_000_000 else {
            throw ClientError("页面「\(title)」是空的或太大。")
        }
        let csp = ((item["_meta"] as? [String: Any])?["ui"] as? [String: Any])?["csp"] as? [String: Any] ?? [:]
        func hosts(_ key: String) -> String {
            guard online else { return "" }
            // Strict, because these become part of a header.
            return (csp[key] as? [String] ?? []).prefix(40).filter { $0.wholeMatch(of: /(https|wss):\/\/(\*\.)?[A-Za-z0-9.\-]+(:[0-9]{1,5})?\/?/) != nil }.map { " " + $0 }.joined()
        }
        let files = hosts("resourceDomains"), calls = hosts("connectDomains"), frames = hosts("frameDomains")
        return Document(html: html, rules: ["default-src 'none'", "script-src 'self' 'unsafe-inline'" + files, "style-src 'self' 'unsafe-inline'" + files,
            "img-src 'self' data:" + files, "font-src 'self' data:" + files, "media-src 'self' data:" + files,
            "connect-src" + (calls.isEmpty ? " 'none'" : calls), "frame-src" + (frames.isEmpty ? " 'none'" : frames),
            "object-src 'none'", "form-action 'none'", "base-uri 'none'"].joined(separator: "; "))
    }
}
