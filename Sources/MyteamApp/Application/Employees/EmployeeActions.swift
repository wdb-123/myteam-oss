import Foundation
import MyteamCore

extension DemoStore {
    var editing: EmployeeForm? {
        get { employees.editing }
        set { employees.editing = newValue }
    }
    var editingSecretary: Bool {
        get { employees.editingSecretary }
        set { employees.editingSecretary = newValue }
    }
    var hiring: Decision? {
        get { employees.hiring }
        set { employees.hiring = newValue }
    }

    var conversationRoster: [Role] { employees.roster(in: workspace) }

    /// Creates the member with one save, or changes nothing.
    @discardableResult func hire(_ form: EmployeeForm, for decision: Decision) -> Bool {
        do { try saveEmployee(form, for: decision); return true }
        catch { warning = error.localizedDescription; return false }
    }

    func form(for role: Role) -> EmployeeForm {
        EmployeeForm(role: role, state: workspace.roles[role] ?? RoleState())
    }

    func saveSecretary(_ name: String, avatar: Int) throws {
        guard live, !locked, plan == nil else { throw ClientError("当前无法修改秘书。") }
        try commit { try employees.saveSecretary(name, avatar: avatar, in: &$0) }
        editingSecretary = false
    }

    @discardableResult func saveEmployee(_ form: EmployeeForm, for decision: Decision? = nil) throws -> Role {
        guard live, !locked, plan == nil else { throw ClientError("当前无法编辑员工。") }
        var form = form
        if form.engine == .claude {
            if form.directory == nil { form.directory = try CageRuntime.chatDirectory().path }
            if form.access == .workspaceWrite, let path = form.directory,
               !CageRuntime.isCheckout(URL(fileURLWithPath: path)) {
                throw ClientError("请选择已在 Cage 共享的独立 Git 副本，或改用仅聊天。")
            }
        }
        let (employee, reset) = try commit { try employees.save(form, decision: decision, in: &$0) }
        if reset { chat.resetModels(for: employee) }
        if fileRole == employee || workspace.roles[fileRole] == nil { fileRole = employee }
        if expandedRole == employee { expandedRole = nil }
        editing = nil
        hiring = nil
        return employee
    }

    func toggleCache(_ role: Role) {
        var form = form(for: role)
        form.cached.toggle()
        do { try saveEmployee(form) } catch { warning = error.localizedDescription }
    }

    func bind(_ role: Role, directory: URL) {
        let path = directory.resolvingSymlinksInPath().path
        guard canEditTeam, (try? commit { $0.projects.bind(role, to: path) }) == true else { return }
        selectFiles(role)
    }

    func unbind(_ role: Role) {
        guard canEditTeam else { return }
        _ = try? commit { $0.projects.bind(role, to: nil) }
    }

    func configure(_ role: Role, _ engine: Engine, reset: Bool = false) {
        guard canEditTeam, let state = workspace.roles[role], state.current == nil, reset || state.engine != engine else { return }
        if engine == .claude && state.directory == nil && !reset {
            var member = form(for: role)
            member.engine = engine
            do { try saveEmployee(member) } catch { warning = error.localizedDescription }
            return
        }
        try? commit { $0.projects.configure(role, engine: engine, reset: reset) }
        chat.resetModels(for: role)
    }
}
