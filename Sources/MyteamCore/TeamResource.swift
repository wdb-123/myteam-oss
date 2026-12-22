import Foundation

/// A short, reviewable extract. No link to a live tool or its credentials.
public struct TeamResource: Identifiable, Codable, Equatable, Sendable {
    public enum Topic: String, CaseIterable, Codable, Sendable {
        case training = "模型训练", data = "数据处理", compute = "算力资源", device = "设备", network = "网络"

        private var terms: [String] {
            switch self {
            case .training: ["训练","微调","权重","检查点","学习率","训练集","推理模型","checkpoint","epoch","batch_size","finetune","lora","pytorch","deepspeed","torchrun","train.py"]
            case .data: ["数据集","数据处理","数据清洗","数据标注","数据采集","预处理","数据转换","数据回放","样本","dataset","parquet","jsonl","rosbag","hdf5"]
            case .compute: ["算力","显存","显卡","服务器","算力节点","集群","gpu","cuda","a100","a800","h100","h800","4090","5090","slurm","nvidia"]
            case .device: ["设备","机器人","相机","传感器","机械臂","工控机","控制器","关节","固件","串口","realsense","jetson","usb"]
            case .network: ["网络","网关","网段","网卡","端口","路由器","内网","主机地址","交换机","vpn","wireguard","ssh","ethernet","dns","局域网"]
            }
        }

        /// How the company files it.
        public var field: Field {
            switch self {
            case .training: .model
            case .data: .data
            case .compute, .network: .operations
            case .device: .device
            }
        }

        public static func matches(_ text: String) -> [Self] {
            let lower = text.lowercased()
            return allCases.filter { topic in topic.terms.contains(where: lower.contains) }
        }
    }

    public enum Field: String, CaseIterable, Codable, Sendable {
        case device = "设备", operations = "运维", model = "算法与模型", data = "数据", code = "软件开发"
    }

    public var id: UUID
    public internal(set) var project: String
    public let source: String
    public let date: Date?
    public let topics: [Topic]
    public var text: String
    public var duty: String
    public var leadID: String?
    public let direct: Bool
    public var sessionID: String?
    public var archived: Bool?

    public struct Key: Hashable, Sendable {
        let project, text: String
    }

    public var key: Key { Key(project: project, text: text) }
    fileprivate struct Delivery: Hashable {
        let key: Key
        let leadID, sessionID, duty: String?
    }
    fileprivate var delivery: Delivery {
        Delivery(key: key, leadID: leadID, sessionID: sessionID, duty: leadID == nil ? duty : nil)
    }
    // Old tool extracts sometimes recorded a suggested owner as the speaker.
    var requiresTalkAccess: Bool { direct || sessionID != nil || leadID != nil }

    private static let unsafe = try! NSRegularExpression(pattern: MemoryNotes.secret + #"|(?i:密码|密钥|私钥|口令|凭证|授权码|验证码|令牌|password|passwd|secret|token|api[ _-]?key|bearer|authorization|cookie|credential|private.key|sshpass|ssh-[a-z]+|\.pem\b|\.env\b|id_rsa|://[^\s/]*@|[\w.-]+@[\w.-]+|[?&][\w-]+=|[a-zA-Z0-9_+/=-]{32,})"#)
    static func sensitive(_ text: String) -> Bool {
        unsafe.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }
    public var shareable: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.count <= 360 &&
        !Self.sensitive(text) && !Self.sensitive(source) && !topics.isEmpty && !project.isEmpty && !duty.isEmpty
    }

    /// Newest distinct lines first. Reject the whole message on a credential signal
    /// so that a label and a value on different lines cannot get separated.
    public static func extract(_ entries: [TimelineEntry], project: String, duty: String = "研发") -> [Self] {
        var rows: [Self] = [], seen = Set<String>()
        for entry in entries.reversed() {
            for (kind, message) in [("回复",entry.reply), ("提问",entry.user)] {
                guard !sensitive(message) else { continue }
                let source = [entry.member ?? "直接对话", entry.engine?.rawValue ?? "未知工具", kind].joined(separator: " · ")
                guard !sensitive(source) else { continue }
                for part in message.split(whereSeparator: { $0.isNewline || $0 == "。" || $0 == "；" }) {
                    let text = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard (4...360).contains(text.count), !text.contains("```") else { continue }
                    let topics = Topic.matches(text)
                    guard !topics.isEmpty, seen.insert(text).inserted else { continue }
                    rows.append(Self(id: UUID(), project: project, source: source, date: entry.date,
                                     topics: topics, text: text, duty: duty, direct: entry.member == nil))
                }
            }
        }
        return rows
    }
}

public extension Workspace {
    /// Old callers' name for the extracts a job may read. Kept for the session board and devices.
    func resourceBackground(for role: Role, business: Business, task: String) -> String {
        referenceBackground(for: role, business: business, task: task)
    }
}
