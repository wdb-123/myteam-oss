import Foundation

/// Tasks carry a snapshot of the employee's profile. Identity survives renames.
public struct Role: Identifiable, Hashable, Sendable, Codable {
    public let rawValue: String
    public var id: String { rawValue }
    public let title: String
    public let responsibility: String
    public let keywords: [String]
    public let index: Int
    let unit: Department?
    public var department: Department {
        unit ?? Department.infer(([title, responsibility] + keywords).joined(separator:" "))
    }
    public static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }

    init(_ id: String, _ title: String, _ job: String, _ words: [String], _ avatar: Int, unit: Department? = nil) {
        self.unit = unit
        rawValue = id
        self.title = title
        responsibility = job
        keywords = words
        index = avatar
    }
    public init(from decoder: Decoder) throws {
        if let key = try? decoder.singleValueContainer().decode(String.self),
           let original = Self.allCases.first(where: { $0.id == key }) {
            self = original
            return
        }
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(try c.decode(String.self, forKey: .rawValue), try c.decode(String.self, forKey: .title),
                  try c.decode(String.self, forKey: .responsibility), try c.decode([String].self, forKey: .keywords),
                  try c.decode(Int.self, forKey: .index), unit:try c.decodeIfPresent(Department.self,forKey:.unit))
    }

    // Built-in coordinator, never a project execution target.
    // This is who it is before the user chooses a name and a picture; show `Workspace.secretary`, compare with this one.
    public static let secretary = Role("secretary", "秘书", "秘书", [], 5)
    /// Teams from before it could be changed keep whom they know.
    static let firstSecretary = Role("secretary", "钟大屁", "秘书", [], EmployeeAvatar.chikorita)
    /// Its own name and the job, which always works.
    public var callNames: [String] { title == responsibility ? [title] : [title, responsibility] }

    static func secretary(named name: String, avatar: Int) throws -> Role {
        guard EmployeeAvatar.supports(avatar) else { throw ClientError("请选择头像。") }
        return Role(secretary.id, try checked(name: name), secretary.responsibility, [], avatar)
    }
    static func checked(name: String) throws -> String {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        let rejected = CharacterSet.controlCharacters.union(.init(charactersIn: "@＠,，:：;；"))
        guard (1...24).contains(title.count), title.rangeOfCharacter(from: rejected) == nil else {
            throw ClientError("姓名需为 1–24 个字，不含 @、逗号、冒号、分号或换行。")
        }
        return title
    }

    // Only the demo and the legacy JSON reader use this roster.
    public static let xdec = Role("xdec","X-Dec","回归测试",["回归", "识别", "感知", "xdec"],0)
    public static let workstation = Role("workstation","Workstation","构建检查",["构建", "工作站"],1)
    public static let robot = Role("robot","X-Robot","机器人联调",["联调", "机器人"],2)
    public static let ether = Role("ether","Ether","通信检查",["通信", "总线"],3)
    public static let gripper = Role("gripper","夹爪控制","动作验证",["夹爪"],4)
    public static let diagnostics = Role("diagnostics","设备自检","设备巡检",["自检", "巡检"],5)
    public static let pi = Role("pi","Pi0.5","训练评估",["掉点", "训练指标", "训练日志", "模型评估", "pi05"],6)
    public static let center = Role("center","Center","服务维护",["中心服务"],7)
    public static let a800 = Role("a800","A800 训练","模型训练",["a800", "模型训练", "训练任务", "训练进度", "检查点"],8)
    public static let data = Role("data","数据处理","数据清洗",["清洗", "数据集", "预处理"],9)
    public static let remote = Role("remote","远程运维","连接检查",["ssh", "连接", "网络", "连通"],10)
    public static let release = Role("release","发布工具","版本打包",["打包", "发布", "版本包"],11)
    public static let allCases: [Role] = [.xdec,.workstation,.robot,.ether,.gripper,.diagnostics,.pi,.center,.a800,.data,.remote,.release]
}

/// Stable avatar IDs are independent of the demo employee roster.
public enum EmployeeAvatar {
    public static let robots = 0..<12
    public static let gengar = 12
    public static let chikorita = 13
    // IDs are stored in employee_avatars; display order must not change them.
    public static let pokemon: [(id: Int, asset: String, label: String)] = [
        (gengar, "gengar", "耿鬼"), (chikorita, "chikorita", "菊草叶"),
        (14, "pikachu", "皮卡丘"), (15, "charizard", "喷火龙"),
        (16, "blastoise", "水箭龟"), (17, "psyduck", "可达鸭"),
        (18, "meowth", "喵猫")
    ]

    static func supports(_ index: Int) -> Bool {
        robots.contains(index) || pokemon.contains { $0.id == index }
    }
}

public enum EmployeeAccess: String, Sendable, CaseIterable {
    case readOnly = "read-only"
    case workspaceWrite = "workspace-write"

    public var label: String { self == .readOnly ? "只读" : "工作区读写" }
    /// What a member gets without anyone choosing: read and write in a folder that can be granted.
    /// A shared Mac grant also works for projects outside the Cage VM.
    public static func byDefault(_ engine: Engine, in directory: String?) -> EmployeeAccess {
        canGrant(in: directory) ? .workspaceWrite : .readOnly
    }
    public static func canGrant(in directory: String?) -> Bool {
        guard let directory, directory.hasPrefix("/"), directory != "/", directory != CageRuntime.chatURL.path,
              directory != FileManager.default.homeDirectoryForCurrentUser.path else { return false }
        let url = URL(fileURLWithPath: directory, isDirectory: true)
        return url.resolvingSymlinksInPath().path == directory &&
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }
}

public struct EmployeeForm: Identifiable, Sendable {
    public let id = UUID()
    public let original: Role?
    public var name: String
    public var job: String
    public var words: String
    public var avatar: Int
    public var unit: Department?
    public var directory: String? { didSet {
        guard directory != oldValue else { return }
        // Every member reads and writes in the project it is bound to. Only a folder that cannot be granted stays read-only.
        access = EmployeeAccess.byDefault(engine, in: directory)
    } }
    public var engine: Engine { didSet {
        guard engine != oldValue else { return }
        access = EmployeeAccess.byDefault(engine, in: directory)
        backups.removeAll { $0.engine == engine }
    } }
    /// Tools that may continue this member's work when the preferred one has no quota left.
    public var backups: [BackupEngine]
    public var access: EmployeeAccess
    public var cached: Bool
    /// The member's own instructions, the same for every tool.
    public var handbook: String
    /// The lead's ID. A name is accepted too and resolved when saving.
    public var lead: String?

    public init(role: Role? = nil, state: RoleState = .init()) {
        original = role
        name = role?.title ?? ""
        job = role?.responsibility ?? ""
        words = role?.keywords.joined(separator: "，") ?? ""
        avatar = role?.index ?? 0
        unit = role?.unit
        directory = state.directory
        engine = state.engine
        access = state.access
        backups = state.backups
        cached = state.isCached
        handbook = state.handbook ?? ""
        lead = state.lead
    }

    func profile() throws -> Role {
        let title = try Role.checked(name: name)
        let job = job.trimmingCharacters(in: .whitespacesAndNewlines)
        guard (1...1500).contains(job.count) else { throw ClientError("请填写 1–1500 字的岗位职责。") }
        guard EmployeeAvatar.supports(avatar) else { throw ClientError("请选择头像。") }
        var seen = Set<String>()
        let tags = words.components(separatedBy: .init(charactersIn: ",，;；、\n")).map {
            $0.trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        guard tags.count <= 30, tags.allSatisfy({ $0.count <= 40 }) else { throw ClientError("最多 30 个关键词，每个不超过 40 字。") }
        return Role(original?.id ?? id.uuidString, title, job, tags, avatar, unit:unit)
    }
}
