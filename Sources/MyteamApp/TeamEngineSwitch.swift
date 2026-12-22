import SwiftUI
import MyteamCore

/// One entry in the AI status panel: move every on-duty member to one tool, or undo that.
struct TeamEngineSwitch: View {
    let store: DemoStore
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("全员 AI 工具").fontWeight(.semibold)
                Spacer()
                if store.employees.lastTeamSwitch != nil {
                    Button("恢复切换前") { note = store.restoreTeam() }.controlSize(.small)
                }
                Menu("全员换成") {
                    ForEach(Engine.allCases, id: \.self) { engine in
                        let refusal = store.teamSwitchRefusal(engine)
                        Button(engine.displayName + (refusal.map { " · \($0)" } ?? "")) { note = store.switchTeam(to: engine) }
                            .disabled(refusal != nil)
                    }
                }.fixedSize().controlSize(.small)
            }
            Text(note ?? "在岗员工都换成同一个工具的默认模型。正在做任务的员工跳过。")
                .font(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
        }
    }
}
