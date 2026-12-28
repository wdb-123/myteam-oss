import Foundation

extension Initiative {
    public static func importedGoal(_ data: Data, existing: [Initiative]) throws -> String {
        guard data.count <= 32768, var text = String(data: data, encoding: .utf8),
              !text.contains("\0") else { throw ClientError("请选择 32 KB 以内的 UTF-8 文本。") }
        if text.first == "\u{FEFF}" { text.removeFirst() }
        let item = try Initiative(goal: text)
        guard !existing.contains(where: { $0.goal == item.goal }) else {
            throw ClientError("已有相同项目，请从项目列表查看。")
        }
        return item.goal
    }
}
