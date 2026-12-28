import Foundation

extension Workspace {
    /// Keep configured legacy slots and referenced identities, never seed a real team from fixtures.
    mutating func migrateSlots() {
        let referenced = Set(artifacts.map(\.role) + events.flatMap { event -> [Role] in
            switch event.kind {
            case .dispatch(let tasks): return tasks.map(\.role)
            case .report(let employee, _, _): return [employee]
            default: return []
            }
        })
        for role in employees {
            guard let state = roles[role], state.position == nil else { continue }
            if state.directory == nil && state.thread == nil && state.linkedSource == nil && state.history.isEmpty
                && state.engine == .codex && state.retry == nil && !referenced.contains(role) {
                roles.removeValue(forKey: role)
            } else {
                roles[role]?.position = role.index
                roles[role]?.cached = true
            }
        }
    }

    public mutating func nameSecretary(_ name: String, avatar: Int) throws {
        guard live else { throw ClientError("演示里不能修改，请先回到我的团队。") }
        let next = try Role.secretary(named: name, avatar: avatar)
        guard !employees.contains(where: { $0.title.lowercased() == next.title.lowercased() }) else { throw ClientError("已有员工叫这个名字，请换一个。") }
        secretary = next
    }

    @discardableResult
    public mutating func upsert(_ form: EmployeeForm) throws -> Role {
        guard live else { throw ClientError("演示名册不支持修改。") }
        let role = try form.profile()
        guard role.title == form.original?.title || !secretary.callNames.contains(where: { $0.lowercased() == role.title.lowercased() }) else {
            throw ClientError("这个名字用于团队秘书，请换一个员工名。")
        }
        guard (form.original != nil) == (roles[role] != nil) else { throw ClientError("员工记录已变更，请重新打开。") }
        guard !employees.contains(where: { $0 != role && $0.title.lowercased() == role.title.lowercased() })
        else { throw ClientError("姓名已被占用，请检查在岗和缓存员工。") }
        guard roles[role]?.current == nil, roles[role]?.pending.isEmpty != false else {
            throw ClientError("该员工有任务，结束后才能修改或移入缓存。")
        }
        if form.access == .workspaceWrite && !EmployeeAccess.canGrant(in: form.directory) {
            throw ClientError("请先选择有效的项目文件夹，不能向根目录或用户主目录授权。")
        }
        var lead: Role?
        if let wanted = form.lead {
            lead = employees.first { $0.id == wanted } ?? employees.first { $0.title == wanted } ?? employees.first { $0.shortName == wanted }
            guard let lead, lead != role else { throw ClientError("没有找到上级「\(wanted)」。") }
            guard roles[lead]?.lead == nil else { throw ClientError("\(lead.title) 自己也有上级。部门只有一层，请选直接向你汇报的成员。") }
            guard team(of: role).isEmpty else { throw ClientError("\(role.title) 还带着下属，不能再归到别人名下。") }
        }
        var state = roles.removeValue(forKey: role) ?? RoleState()
        state.lead = lead?.id
        if state.position == nil { state.position = (roles.values.compactMap(\.position).max() ?? -1) + 1 }
        state.cached = form.cached
        let changedDirectory = state.directory != form.directory
        if state.engine != form.engine || changedDirectory {
            // The form states the grant itself, applied below.
            state.move(to: form.engine, directory: form.directory)
            state.retry = nil
            state.history.append("项目设置：\(form.engine.rawValue) · \(form.directory ?? "未绑定")" + (state.thread == nil ? "" : " · 继续原会话"))
        }
        state.backups = form.backups.filter { $0.engine != form.engine }
        let handbook = form.handbook.trimmingCharacters(in: .whitespacesAndNewlines)
        guard handbook.count <= HireRequest.handbookLimit else { throw ClientError("配置文件最多 \(HireRequest.handbookLimit) 字。") }
        state.handbook = handbook.isEmpty ? nil : handbook
        if state.access != form.access {
            state.access = form.access
            state.history.append("执行权限：\(form.access.label) · \(form.directory ?? "未绑定")")
        }
        roles[role] = state
        if changedDirectory { refreshTopics(for:role) }
        return role
    }

    public mutating func configure(_ role: Role, engine: Engine, reset: Bool = false) {
        guard live, var state = roles[role], state.current == nil, reset || state.engine != engine else { return }
        state.changeTool(to: engine, directory: state.directory)
        state.backups.removeAll { $0.engine == engine }
        if reset { state.startOver(at: events.count) }
        state.history.append("\(engine.rawValue) · " + (state.thread != nil ? "继续原会话" :
            state.linkedSource != nil ? "下次从原对话开分支" : "下次将新建会话"))
        roles[role] = state
    }
}
