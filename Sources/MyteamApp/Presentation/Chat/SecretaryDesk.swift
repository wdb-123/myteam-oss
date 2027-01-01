import SwiftUI
import MyteamCore

struct TeamChatRow: View {
    let store: AppStore

    var body: some View {
        let selected = store.showingChat && store.groupFilter == nil && store.chat.activeBranch == nil
        Button { store.openChat(nil) } label: {
            HStack(spacing: 7) {
                Image(systemName: "person.3.fill").frame(width: 35)
                Text("团队群聊").fontWeight(.semibold)
                Spacer(minLength: 0)
                Text("自动指派").scaledFont(.caption).foregroundStyle(Palette.fine)
            }.lineLimit(1).padding(8).contentShape(Rectangle())
                .background(selected ? Palette.blue.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 7))
        }.buttonStyle(.plain).disabled(store.plan != nil).padding(.horizontal, 6)
            .help("查看全部成员的消息，交给秘书分工或 @ 指定员工").accessibilityIdentifier("team-chat")
    }
}

struct SecretaryRow: View {
    let store: AppStore
    var body: some View {
        let role = store.workspace.secretary
        HStack(spacing: 5) {
            Button { store.openMemberMessages(role) } label: {
                HStack(spacing: 7) {
                    Portrait(role: role, edge: 35, running: store.routingJob != nil || !store.secretaryQueue.isEmpty)
                        .overlay(alignment: .topTrailing) { UnreadDot(store: store, role: role) }
                    VStack(alignment: .leading, spacing: 3) {
                        Text(role.title).fontWeight(.semibold)
                        Text(store.routingJob != nil ? "正在推荐负责人" : store.secretaryQueue.isEmpty ? "统筹分工 · 日程准备" : "正在处理 · \(store.secretaryQueue.count) 项")
                            .scaledFont(.caption).foregroundStyle(Palette.fine)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }.lineLimit(1).contentShape(Rectangle())
            }.buttonStyle(.plain).help("直接和秘书对话、安排日程或准备材料")
            Button { store.mention(role) } label: {
                Image(systemName: "at").foregroundStyle(Palette.fine).frame(width: 20, height: 22)
            }.buttonStyle(.plain).help("在团队群聊 @秘书").disabled(store.plan != nil)
            Button { store.employees.editingSecretary = true } label: {
                Image(systemName: "gearshape").foregroundStyle(Palette.fine).frame(width: 20, height: 22).contentShape(Rectangle())
            }.buttonStyle(.plain).disabled(store.plan != nil).help("秘书设置").accessibilityLabel("秘书设置")
        }.padding(7).background(store.personalOnly ? Palette.blue.opacity(0.10) : .clear, in: RoundedRectangle(cornerRadius: 7))
    }
}

struct SecretaryBrief: View {
    let store: AppStore
    let id: UUID
    @State private var choosing = false
    var body: some View {
        if let item = store.todos.first(where: { $0.id == id }) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Label(item.agendaLabel, systemImage: "calendar").foregroundStyle(Palette.fine)
                    Text(verbatim: item.text).scaledFont(.title.bold()).textSelection(.enabled)
                    if let request = item.preparationRequest { Text(request).foregroundStyle(Palette.fine) }
                    HStack {
                        Portrait(role: store.workspace.secretary, edge: 30)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(store.workspace.secretary.title).bold().lineLimit(1)
                            HStack(spacing: 6) {
                                Text(store.preparationStatus(item)).layoutPriority(1)
                                if let model = item.preparation?.model { Text(model.label).lineLimit(1).truncationMode(.middle) }
                            }.scaledFont(.caption).foregroundStyle(Palette.fine)
                        }
                        Spacer(minLength: 0)
                        if store.secretaryQueue.first == id {
                            Button("停止准备") { store.secretaryJob?.cancel() }
                        } else if !store.secretaryQueue.contains(id), item.done == nil, item.due != nil {
                            Button(item.preparation == nil ? "让秘书准备…" : "重新准备…") { choosing = true }
                                .popover(isPresented: $choosing) {
                                    ModelPicker(store: store, selection: item.preparation?.model, forBrief: true,
                                                title: "选择模型并开始准备") { choice in
                                        choosing = false
                                        store.prepareAgain(item, using: choice ?? store.defaultSecretaryModel)
                                    }
                                }
                        }
                    }
                    if let failure = item.preparation?.failure {
                        Text("日程已保留。\(failure)").foregroundStyle(Palette.fine).textSelection(.enabled)
                    }
                    Divider()
                    if let result = item.preparation?.result {
                        if item.preparation?.failure != nil || store.secretaryQueue.contains(id) { Text("上一次的准备材料").bold() }
                        MarkdownReply(result, report: true)
                    } else {
                        Text("准备材料会保存在这条日程下。可在「个人待办」中修改日期、标记完成或删除。").foregroundStyle(Palette.fine)
                    }
                }.padding(20).frame(maxWidth: 900, alignment: .leading).frame(maxWidth: .infinity)
            }
        } else {
            ContentUnavailableView("这条日程已删除", systemImage: "calendar")
        }
    }
}
