import Foundation
import CryptoKit

/// A Mac connection is resolved by OpenSSH on every request. Only the destination
/// travels over MCP. Configuration, keys, jumps and the agent socket stay on the Mac.
public struct MacSSH: Sendable {
    private static var marker: URL { ProjectSSH.home.appendingPathComponent("share-mac-ssh") }
    public static var shared: Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: marker.path),
              a[.type] as? FileAttributeType == .typeRegular, a[.ownerAccountID] as? UInt32 == getuid(),
              let mode = a[.posixPermissions] as? Int, mode & 0o077 == 0 else { return false }
        return (try? Data(contentsOf: marker)) == Data("v1\n".utf8)
    }

    public static func setShared(_ enabled: Bool) throws {
        if !enabled {
            if shared { try FileManager.default.removeItem(at: marker) }
            return
        }
        try Data("v1\n".utf8).write(to: marker, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: marker.path)
    }

    static func enabled(_ project: String) -> Bool {
        shared && (EmployeeAccess.canGrant(in: project) || project == CageRuntime.chatURL.path)
    }

    // The Mac grant applies to employee work, including secretary conversations.
    // Internal calls also use the secretary role for translation, routing and review.
    package static func allowsTask(_ task: Assignment, conversation: Bool, access: EmployeeAccess,
                                   shared: Bool, projectGrant: Bool, summary: Bool, live: Bool) -> Bool {
        guard live, !summary, task.readOnly != true else { return false }
        if task.role == .secretary { return conversation && shared }
        if shared { return true }
        return projectGrant && access == .workspaceWrite
    }

    public static func aliases(in config: String) -> [String] {
        var seen = Set<String>()
        var result = [String]()
        for line in config.split(whereSeparator: \.isNewline) {
            let words = line.prefix { $0 != "#" }.split { $0.isWhitespace || $0 == "=" }
            guard words.first?.lowercased() == "host" else { continue }
            for word in words.dropFirst() {
                let value = String(word).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                if validName(value), seen.insert(value.lowercased()).inserted { result.append(value) }
            }
        }
        return result
    }

    static func validName(_ name: String) -> Bool {
        name.wholeMatch(of: /[a-zA-Z0-9][a-zA-Z0-9._-]{0,252}/) != nil
    }

    static var listing: String {
        let config = (try? String(contentsOf: URL.homeDirectory.appendingPathComponent(".ssh/config"), encoding: .utf8)) ?? ""
        let names = aliases(in: config)
        return """
        \(InstallationMemory.hint)
        已共用 Mac SSH。id 可直接填 SSH 别名或 user@host[:port]，无需预登记。先 inspect 核对主机和 GPU，再用 exec 读写文件和执行命令。默认从登录目录开始，用 cd 指定工程。支持 start/jobs/logs/takeover/stop，交接时沿用原 id。下列别名未探测在线状态，未列出的已知地址也可用。
        \(names.joined(separator: " · "))
        """
    }

    public let destination: String
    public let port: Int?
    public init?(_ value: String) {
        let parts = value.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count <= 2 else { return nil }
        let target = String(parts[0])
        guard Self.validName(target) || DeviceRequest(endpoint: target, check: .login) != nil else { return nil }
        if parts.count == 2 {
            guard parts[1].wholeMatch(of: /[0-9]{1,5}/) != nil, let n = Int(parts[1]), (1...65535).contains(n) else { return nil }
            port = n
        } else { port = nil }
        destination = target
    }

    public var arguments: [String] {
        var args = ProjectSSH.sshFlags.filter { $0 != "-n" }
        if let port { args += ["-p", String(port)] }
        return args + ["--", destination]
    }

    func perform(_ action: String, input: [String:Any], engine: Engine) throws -> String {
        if action == "inspect" {
            guard input.count == 2 else { throw ClientError("检查仅接受主机 ID。") }
            let script = """
            h=$(hostname) && u=$(id -un) && printf 'SSH %s@%s\\n' "$u" "$h" || exit 40
            if command -v nvidia-smi >/dev/null; then
              nvidia-smi --query-gpu=index,name,memory.total --format=csv,noheader || echo '无法查询 GPU'
            fi
            """
            let bytes = try ProjectSSH.runSSH(arguments + [script])
            return String(decoding: bytes, as: UTF8.self)
        }
        guard ["exec","start","jobs","logs","takeover","stop"].contains(action) else {
            throw ClientError("Mac SSH 请用 exec 在远端直接读写、编译或测试。")
        }
        // Keep one stable job namespace across tools and restarts, never a path supplied by a caller.
        var p = input
        let target = destination + (port.map { ":\($0)" } ?? "")
        p["id"] = "mac-" + SHA256.hash(data: Data(target.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
        return try ProjectSSH().develop(action, p, actor: engine.rawValue, mac: self)
    }
}
