import Foundation
import MyteamCore
import MyteamEmployees

extension AppStore {
    // Kept for uncommitted AccountPanel/MyteamApp work: Shell/Workbench*.swift
    // binds these sheets on the root. New code uses `employees.x`.
    var editing: EmployeeForm? {
        get { employees.editing }
        set { employees.editing = newValue }
    }
    var editingSecretary: Bool {
        get { employees.editingSecretary }
        set { employees.editingSecretary = newValue }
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
        employees.editingSecretary = false
    }

    @discardableResult func saveEmployee(_ form: EmployeeForm, for decision: Decision? = nil) throws -> Role {
        guard live, !locked, plan == nil else { throw ClientError("当前无法编辑员工。") }
        var form = form
        form.access = EmployeeAccess.byDefault(form.engine, in: form.directory)
        if form.engine == .claude, form.directory == nil {
            form.directory = try CageRuntime.chatDirectory().path
        }
        // Saving a member never mounts a directory in Cage.
        let (employee, reset) = try commit { try employees.save(form, decision: decision, in: &$0) }
        if reset { chat.resetModels(for: employee) }
        if fileRole == employee || workspace.roles[fileRole] == nil { fileRole = employee }
        if employees.expandedRole == employee { employees.expandedRole = nil }
        employees.editing = nil
        employees.hiring = nil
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
        grantProject(path)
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

/// The narrow handle `employees` uses for team-wide switches and grants.
extension AppStore: TeamHost {
    var team: Workspace { workspace }
    var canChangeTeam: Bool { canEditTeam && plan == nil }
    func toolProblem(_ engine: Engine) -> String? {
        let health = health(engine)
        return health.usable ? nil : health.label
    }
    func commitTeam<T>(_ change: (inout Archive) throws -> T) throws -> T { try commit(change) }
    func resetChatModels(for role: Role) { chat.resetModels(for: role) }
}

extension AppStore {
    /// Kept for uncommitted AccountPanel/MyteamApp work: Shell/Workbench*.swift
    /// still reads it on the root. New code uses `employees.expandedRole`.
    var expandedRole: Role? {
        get { employees.expandedRole }
        set { employees.expandedRole = newValue }
    }
}
