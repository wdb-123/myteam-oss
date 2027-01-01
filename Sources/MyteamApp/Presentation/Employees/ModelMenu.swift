import SwiftUI
import MyteamCore

/// Use CLI IDs, not display names. In particular, grok-* and cursor-grok-* are separate products.
struct CursorModelGroups {
    var automatic: [AgentModel] = []
    var featured: [AgentModel] = []
    var variants: [AgentModel] = []
    var others: [AgentModel] = []

    init(_ models: [AgentModel]) {
        for model in models where model.engine == .cursor {
            let id = model.id.lowercased()
            if id == "auto" || model.isCurrent || model.isDefault {
                automatic.append(model)
            } else if id == "composer" || id.hasPrefix("composer-") || id.hasPrefix("cursor-grok-") {
                if id.hasSuffix("-fast") || ["-low", "-medium", "-xhigh"].contains(where: id.hasSuffix) {
                    variants.append(model)
                } else {
                    featured.append(model)
                }
            } else {
                others.append(model)
            }
        }
        featured.sort { $0.id.localizedStandardCompare($1.id) == .orderedDescending }
    }
}

struct ModelMenu: View {
    let store: AppStore
    let onSelect: () -> Void
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: {
            HStack(spacing: 4) {
                Text(store.personalOnly ? store.secretaryModel.label : store.chatModel?.label ?? (store.teamModel.engine == nil ? "模型 · 员工默认" : store.teamModel.label))
                    .lineLimit(1).truncationMode(.middle)
                Image(systemName: "chevron.down").scaledFont(.caption2.bold())
            }.scaledFont(.caption.weight(.medium)).foregroundStyle(store.chatModel == nil ? Palette.ink : Palette.blue)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 170, alignment: .leading).fixedSize(horizontal: true, vertical: false)
        .help(store.chatModel?.label ?? "选择本次对话的工具和模型")
        .popover(isPresented: $open) {
            ModelPicker(store: store, selection: store.chatModel, forBrief: store.personalOnly) { choice in
                store.chooseModel(choice)
                open = false
                onSelect()
            }
        }
    }
}

struct ModelPicker: View {
    let store: AppStore
    let selection: ModelChoice?
    let forBrief: Bool
    var title = "对话模型"
    let select: (ModelChoice?) -> Void
    @State private var filter: Engine?
    @State private var query = ""
    @State private var showVariants = false
    @State private var showOthers = false
    private var directory: ModelDirectory { store.models }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).scaledFont(.headline)
                Spacer()
                if !directory.loading.isEmpty { ProgressView().controlSize(.small) }
                Button {
                    Task {
                        async let login: Void = store.checkLogin(includeQuota: false)
                        await directory.refresh(force: true)
                        await login
                    }
                } label: { Image(systemName: "arrow.clockwise") }
                .buttonStyle(.plain).disabled(!directory.loading.isEmpty).help("重新检查登录和模型列表")
            }
            TextField("搜索工具、模型名称或 ID", text: $query).textFieldStyle(.roundedBorder)
            Picker("工具", selection: $filter) {
                Text("全部").tag(nil as Engine?)
                ForEach(Engine.allCases, id: \.self) { engine in
                    Text(engine.displayName).tag(Optional(engine))
                }
            }.pickerStyle(.segmented).labelsHidden()
            option(nil, forBrief ? "自动选择已登录的工具" : "跟随员工设置", subtitle: nil, enabled: true)
            Divider()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(Engine.allCases, id: \.self) { engine in
                        if filter == nil || filter == engine { section(engine) }
                    }
                }
            }.id((filter?.rawValue ?? "") + query)
            Divider()
            Text(forBrief ? "准备材料只发送本条日程和要求。推荐负责人会发送需求与候选员工的姓名、职责。Cursor 可能保留会话记录。" : "仅影响后续消息。切换工具会带上本项目中与该成员的对话。三个 AI 共用「连接设置」中授权的 Mac 项目。")
                .scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize(horizontal: false, vertical: true)
        }
        .padding(16).frame(width: 432, height: 516)
        .foregroundStyle(Palette.ink).background(Palette.page)
        .onAppear {
            filter = selection?.engine
            Task { await directory.refresh() }
        }
    }


    @ViewBuilder private func section(_ engine: Engine) -> some View {
        let rows = directory.rows[engine] ?? []
        let status = store.status[engine] ?? "检查中"
        let enabled = status == "已登录" && directory.errors[engine] != "未安装"
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = term.isEmpty || engine.rawValue.localizedCaseInsensitiveContains(term)
        let matches = all ? rows : rows.filter { ($0.name + " " + $0.id).localizedCaseInsensitiveContains(term) }
        let defaultRow = rows.first { $0.isDefault }
        HStack {
            Text(engine.displayName).fontWeight(.semibold)
            if directory.loading.contains(engine) && rows.isEmpty {
                Text("加载中…")
            } else {
                Text("\(matches.count) 项").monospacedDigit()
            }
            Spacer()
            Text(status)
        }.scaledFont(.caption).foregroundStyle(Palette.fine).padding(.vertical, 5)
        if let error = directory.errors[engine], error != "未安装" {
            Text((rows.isEmpty ? "" : "显示上次列表 · ") + error)
                .scaledFont(.caption).foregroundStyle(.orange).lineLimit(2).help(error)
        }
        if (all || (engine == .claude && matches.contains { $0.id == "default" })),
           directory.errors[engine] != "未安装" {
            if engine == .claude {
                option(ModelChoice(engine: .claude), "跟随 Cage 默认模型", subtitle: defaultRow?.name, enabled: enabled)
            } else {
                let current = rows.first { $0.isCurrent } ?? defaultRow
                let detail = current.map { ($0.isCurrent ? " · 当前 " : " · 默认 ") + $0.name } ?? ""
                option(ModelChoice(engine: engine), "跟随 \(engine.rawValue) 设置" + detail, subtitle: nil, enabled: enabled)
            }
        }
        if engine == .cursor && all {
            let groups = CursorModelGroups(matches)
            modelRows(groups.automatic, enabled: enabled)
            if !groups.featured.isEmpty || !groups.variants.isEmpty {
                Text("Cursor 模型 · Composer 和 Cursor Grok")
                    .scaledFont(.caption.weight(.semibold)).foregroundStyle(Palette.fine).padding(.vertical, 5)
                modelRows(groups.featured, enabled: enabled)
                expandable("更多速度与推理档位", groups.variants, open: $showVariants, enabled: enabled)
            }
            expandable("其他模型", groups.others, open: $showOthers, enabled: enabled)
        } else {
            modelRows(matches.filter { $0.engine != .claude || $0.id != "default" }, enabled: enabled)
        }
        if !all && matches.isEmpty && !directory.loading.contains(engine) && directory.errors[engine] == nil {
            Text("无匹配模型").scaledFont(.caption).foregroundStyle(Palette.fine)
        }
    }

    @ViewBuilder private func expandable(_ title: String, _ rows: [AgentModel], open: Binding<Bool>, enabled: Bool) -> some View {
        if !rows.isEmpty {
            Button { open.wrappedValue.toggle() } label: {
                HStack {
                    Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right").frame(width: 12)
                    Text(title)
                    Spacer()
                    Text("\(rows.count)").monospacedDigit()
                }.padding(.vertical, 6).padding(.horizontal, 8).contentShape(Rectangle())
            }.buttonStyle(.plain).foregroundStyle(Palette.fine)
            if open.wrappedValue {
                modelRows(rows, enabled: enabled)
            } else if let choice = selection, choice.engine == .cursor, let selected = rows.first(where: { $0.id == choice.id }) {
                modelRows([selected], enabled: enabled)
            }
        }
    }

    private func modelRows(_ rows: [AgentModel], enabled: Bool) -> some View {
        ForEach(rows) { row in
            let choice = ModelChoice(engine: row.engine, id: row.id)
            let badge = row.isDefault ? " · 默认" : row.isCurrent ? " · 当前" : ""
            let name = row.engine == .cursor && row.id.hasPrefix("cursor-grok-") && row.name.hasPrefix("Grok") ? "Cursor " + row.name : row.name
            option(choice, name + badge,
                   subtitle: row.name.caseInsensitiveCompare(row.id) == .orderedSame ? nil : row.id, enabled: enabled)
        }
    }

    private func option(_ choice: ModelChoice?, _ title: String, subtitle: String?, enabled: Bool) -> some View {
        let selected = selection == choice
        return Button { select(choice) } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).scaledFont(.body).lineLimit(1)
                    if let subtitle { Text(subtitle).scaledFont(.caption).foregroundStyle(Palette.fine).lineLimit(1) }
                }
                Spacer()
                if selected { Image(systemName: "checkmark").foregroundStyle(Palette.blue) }
            }.padding(.horizontal, 8).padding(.vertical, 6)
                .background(selected ? Palette.blue.opacity(0.09) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).disabled(!enabled).help(choice?.label ?? title)
    }
}
