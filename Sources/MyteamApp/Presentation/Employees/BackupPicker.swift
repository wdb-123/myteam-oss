import SwiftUI
import MyteamCore

/// The order in which other tools may continue a member's work.
struct BackupPicker: View {
    @Binding var form: EmployeeForm

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                Text("额度用完时").fontWeight(.semibold).fixedSize()
                ForEach(0..<min(form.backups.count + 1, Engine.allCases.count - 1), id: \.self) { slot in picker(slot) }
                Spacer(minLength: 0)
            }
            if form.backups.isEmpty {
                Text("未设置备用引擎，额度用完后任务会停下。").foregroundStyle(Palette.fine)
            } else {
                Text(note).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var note: String {
        var text = "按顺序自动接手，带上该成员的对话记录和项目记忆，权限和该成员相同。"
        if form.access == .workspaceWrite, form.backups.contains(where: { !$0.engine.runsCommands }) { text += "Claude Code 只能改文件，不能编译或测试。" }
        return text
    }

    private func picker(_ slot: Int) -> some View {
        let current = slot < form.backups.count ? form.backups[slot].engine : nil
        let taken = form.backups.enumerated().filter { $0.offset != slot }.map(\.element.engine)
        return HStack(spacing: 5) {
            Picker("备用 \(slot + 1)", selection: Binding(get: { current }, set: { choose($0, slot) })) {
                Text("无").tag(Engine?.none)
                ForEach(Engine.allCases.filter { $0 != form.engine && !taken.contains($0) }, id: \.self) { engine in
                    Text(engine.rawValue).tag(Optional(engine))
                }
            }.labelsHidden().frame(width: 124).accessibilityLabel("第 \(slot + 1) 备用引擎")
        }
    }

    private func choose(_ engine: Engine?, _ slot: Int) {
        if let engine {
            if slot < form.backups.count { form.backups[slot] = BackupEngine(engine: engine) }
            else { form.backups.append(BackupEngine(engine: engine)) }
        } else if slot < form.backups.count { form.backups.remove(at: slot) }
    }
}
