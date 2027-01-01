import SwiftUI
import MyteamCore

/// The lessons one member keeps. Changes apply at once, like approving them in the notification panel.
struct LessonList: View {
    let store: AppStore
    let role: Role
    @State private var editing: UUID?
    @State private var draft = ""
    @State private var onlyProject = false

    private var lessons: [EmployeeLesson] { store.workspace.lessons(of: role).filter { !$0.pending }.sorted { $0.touched > $1.touched } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("\(role.shortName) 的工作经验").scaledFont(.headline)
            Text("你纠正过、确认过的做法。每次派活都会带上，换 AI 工具也不会忘。超过 \(EmployeeLesson.limit) 条时，最久没确认的会先停用。")
                .foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
            if lessons.isEmpty {
                Text("还没有经验。退回任务或在对话里说「以后……」，成员会提出建议，等你确认。").foregroundStyle(Palette.fine)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) { ForEach(lessons) { row($0) } }
                }.frame(maxHeight: 320)
            }
        }.padding(16).frame(width: 460).foregroundStyle(Palette.ink).background(Palette.paper)
    }

    @ViewBuilder private func row(_ item: EmployeeLesson) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if editing == item.id {
                TextField("经验", text: $draft, axis: .vertical).textFieldStyle(.roundedBorder).lineLimit(1...4)
                Toggle("只用在这个项目", isOn: $onlyProject).disabled(item.project == nil && store.workspace.roles[role]?.directory == nil)
                HStack {
                    Button("保存") {
                        store.curate { try $0.revise(item, of: role, text: draft, onlyProject: onlyProject) }
                        editing = nil
                    }.buttonStyle(SoftButton(strong: true))
                    Button("取消") { editing = nil }.buttonStyle(SoftButton())
                }
            } else {
                Text(verbatim: item.text).fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(item.shelved == true ? Palette.fine : Palette.ink)
                HStack(spacing: 8) {
                    Text(scope(item)).scaledFont(.caption).foregroundStyle(Palette.fine).lineLimit(1).truncationMode(.middle)
                    Spacer()
                    Button("修改") { draft = item.text; onlyProject = item.project != nil; editing = item.id }.buttonStyle(.plain).foregroundStyle(Palette.blue)
                    Button("删除", role: .destructive) { store.curate { $0.drop(item, of: role) } }.buttonStyle(.plain).foregroundStyle(.red)
                }
            }
        }.padding(10).background(Palette.rule.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    private func scope(_ item: EmployeeLesson) -> String {
        let place = item.project.map { "只用在 " + URL(fileURLWithPath: $0).lastPathComponent } ?? "所有任务"
        return (item.shelved == true ? "已停用 · " : "") + place + " · 依据「\(item.quote)」"
    }
}
