import Foundation

/// A member may request a particular check. Only the local confirmation card
/// can run it. Neither a model's proposed command nor an SSH alias is executed.
public struct DeviceRequest: Equatable, Sendable {
    public enum Check: String, CaseIterable, Sendable {
        case login = "验证登录", disk = "磁盘空间", load = "系统负载", gpu = "显卡状态"
        public var command: String {
            switch self {
            case .login: "whoami"
            case .disk: "df -h /"
            case .load: "uptime"
            case .gpu: "nvidia-smi --query-gpu=index,name,memory.used,memory.total,utilization.gpu --format=csv"
            }
        }
    }
    public let user, host: String
    public let port: Int
    public let check: Check
    public var endpoint: String { "\(user)@\(host):\(port)" }

    public init?(question: String) {
        let parts = question.split(whereSeparator: \.isWhitespace)
        guard parts.count == 3, parts[0] == "设备检查", let check = Check(rawValue: String(parts[2])) else { return nil }
        self.init(endpoint: String(parts[1]), check: check)
    }

    public init?(endpoint: String, check: Check) {
        guard let match = endpoint.wholeMatch(of: /([a-zA-Z0-9_][a-zA-Z0-9._-]{0,63})@([A-Za-z0-9][A-Za-z0-9._-]{0,252})(?::([0-9]{1,5}))?/),
              let port = Int(match.3 ?? "22"), (1...65535).contains(port) else { return nil }
        (user, host, self.port, self.check) = (String(match.1), match.2.lowercased(), port, check)
    }

    public func matches(_ item: Credential) -> Bool {
        item.kind == .password && (item.state == .kept || item.state == .found) &&
            item.user == user && item.host.lowercased() == host && (item.port.isEmpty ? 22 : Int(item.port)) == port
    }

    public var arguments: [String] {
        ["-F", "/dev/null", "-T", "-o", "StrictHostKeyChecking=yes", "-o", "UpdateHostKeys=no",
         "-o", "ConnectTimeout=8", "-o", "NumberOfPasswordPrompts=1", "-o", "PreferredAuthentications=password",
         "-o", "ClearAllForwardings=yes", "-p", String(port), "-l", user, host, check.command]
    }

    public static let guidance = """
    技术员工需要核对远程设备时，可申请由 Myteam 在本机用已存密码执行一次 SSH 只读检查。确认目标后，在 myteam-ask 代码块只写一行“问题：设备检查 用户名@主机:端口 检查项”。检查项只能写验证登录、磁盘空间、系统负载、显卡状态之一。仅按用户当前要求申请，账号和地址用【设备简报】里的，简报没有时才问一次，勿索要密码。收到检查结果再继续。
    """

    public func allowed(_ decision: Decision, in workspace: Workspace) -> Bool {
        workspace.live && workspace.openDecisions.contains(decision) && Self(question: decision.question) == self &&
            workspace.active.contains { role in
                role.id == decision.employeeID && role.department == .engineering &&
                    workspace.roles[role]?.directory == decision.project
            }
    }
}
