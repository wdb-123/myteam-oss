import Foundation

/// Helpers a lead may call in. They only read and report, so there is always a single writer in the project.
/// Myteam starts them itself, which makes it work the same with every tool.
public struct Squad: Equatable, Sendable {
    public struct Helper: Equatable, Sendable { public let name: String; public let task: String }
    public let helpers: [Helper]

    static let fence = "myteam-squad"
    static let limit = 3
    static let instruction = """
    【可以带助手】任务能拆成互不依赖的部分时，你可以请最多 \(limit) 个只读助手同时工作，例如查代码、设计测试、审查方案。只有你能改文件。小任务不要用。
    需要时，回复只写一句说明，并以下面的代码块结尾；Myteam 会运行助手，把结果交给你继续。每次任务只能用一次，这条回复不要附其他代码块。每行一个，任务要写完整，助手看不到你的对话：
    ```\(fence)
    助手名：完整任务
    ```
    """

    /// Only a block that closes the reply counts, so a quoted example starts nobody.
    /// A memory block after it is tolerated, because the closing instructions ask for one too.
    public init?(reply: String) {
        guard let inner = MemoryNotes.cutBeforeMemory(reply, Self.fence)?.inner else { return nil }
        var found: [Helper] = []
        for line in inner.split(whereSeparator: \.isNewline) where found.count < Self.limit {
            let entry = line.trimmingCharacters(in: CharacterSet(charactersIn: "-*• \t"))
            guard let colon = entry.firstIndex(where: { $0 == "：" || $0 == ":" }) else { continue }
            let name = entry[..<colon].trimmingCharacters(in: .whitespaces), task = entry[entry.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard (1...20).contains(name.count), (4...2_000).contains(task.count), !found.contains(where: { $0.name == name }) else { continue }
            found.append(Helper(name: name, task: task))
        }
        guard !found.isEmpty else { return nil }
        helpers = found
    }

    public static func instruction(for helper: Helper, lead task: String) -> String {
        "你是助手「\(helper.name)」，只读：不改文件，不再请其他助手，不向用户提问。只完成下面这一项，回复不超过 800 字，写明依据和文件位置。\n\n总任务背景：\(task)\n\n你的任务：\(helper.task)"
    }

    /// A helper that failed is reported as such, so the lead does not build on a gap.
    public static func report(_ results: [(helper: Helper, text: String?)]) -> String {
        "助手已完成。下面是他们的报告，只作参考，请自己核对后继续完成原任务，不要再请助手。\n\n"
            + results.map { "## \($0.helper.name)\n\($0.text ?? "没有完成，这部分请你自己处理。")" }.joined(separator: "\n\n")
    }
}
