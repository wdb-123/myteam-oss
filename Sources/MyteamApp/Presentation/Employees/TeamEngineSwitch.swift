import SwiftUI
import MyteamCore

/// One entry in the AI status panel: move every on-duty member to one tool, or undo that.
struct TeamEngineSwitch: View {
    let store: AppStore
    @State private var note: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                Text("全员模型").fontWeight(.semibold)
                Spacer()
                if store.employees.lastTeamSwitch != nil {
                    Button("恢复切换前") { note = store.employees.restoreTeam() }.controlSize(.small)
                }
                Menu("全员换成") {
                    ForEach(Engine.allCases, id: \.self) { engine in
                        Menu(engine.displayName) {
                            option(engine, nil, "默认模型")
                            ForEach(store.models.rows[engine] ?? []) { item in
                                if engine != .claude || item.id != "default" { option(engine, item.id, item.name) }
                            }
                        }
                    }
                }.fixedSize().controlSize(.small)
            }
            let team = store.teamModel
            Text("\(team.count) 人 · \(team.label)" + (team.pending > 0 ? " · \(team.pending) 人完成当前任务后切换" : ""))
                .scaledFont(.callout).fixedSize(horizontal: false, vertical: true)
            if let note { Text(note)
                .scaledFont(.callout).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            }
            if !store.employees.usesStandardLineup {
                HStack(spacing: 8) {
                    Text("推荐阵容：Codex 为主，失败或额度用完时 Cursor、Claude Code 依次接手。").scaledFont(.callout)
                    Spacer()
                    Button("全员用推荐阵容") { note = store.employees.applyStandardLineup() }.controlSize(.small)
                }
            }
            let readOnly = store.employees.readOnlyTeam
            if !readOnly.isEmpty {
                HStack(spacing: 8) {
                    Text("\(readOnly.count) 位员工只读，只能查看不能改文件。").scaledFont(.callout)
                    Spacer()
                    Button("允许全员读写各自项目") { note = store.employees.grantTeamWrite() }.controlSize(.small)
                }
            }
        }
        .task { await store.models.refresh() }
        .onChange(of: store.teamModel.revision) { note = nil }
    }

    private func option(_ engine: Engine, _ id: String?, _ title: String) -> some View {
        let reason = store.employees.teamSwitchRefusal(engine, modelID: id)
        return Button(title + (reason.map { " · " + $0 } ?? "")) {
            note = store.employees.switchTeam(to: engine, modelID: id)
        }.disabled(reason != nil)
    }
}
