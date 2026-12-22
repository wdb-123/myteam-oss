/// Keyboard state for a command palette. The same visible rows drive both
/// the highlighted item and keyboard actions; no search or I/O happens here.
public struct CommandPaletteNavigation: Equatable {
    public enum Row: Hashable, Sendable {
        case command(String)
        case project(String)
        case session(project: String, id: String)
    }

    public struct Project: Equatable {
        public let id: String
        public let sessions: [String]
        public init(id: String, sessions: [String]) {
            self.id = id
            self.sessions = sessions
        }
    }

    public enum Key { case up, down, left, right, confirm }

    public private(set) var selection: Row?
    public private(set) var dismissed = false
    private var expansion: [String: Bool] = [:]

    public init() {}

    public func isExpanded(_ id: String, defaultOpen: Bool) -> Bool {
        expansion[id] ?? defaultOpen
    }

    public func visibleRows(_ projects: [Project], defaultOpen: Bool) -> [Row] {
        projects.flatMap { project in
            [.project(project.id)] + (isExpanded(project.id, defaultOpen: defaultOpen)
                ? project.sessions.map { .session(project: project.id, id: $0) } : [])
        }
    }

    public func highlighted(in rows: [Row]) -> Row? {
        if let selection, rows.contains(selection) { return selection }
        return rows.first
    }

    public mutating func dismiss() { dismissed = true }

    public mutating func toggle(_ project: String, defaultOpen: Bool) {
        expansion[project] = !isExpanded(project, defaultOpen: defaultOpen)
        selection = .project(project)
    }

    /// Returns a command or session only when the user explicitly activates it.
    /// Project activation changes expansion locally; it never sends a message.
    @discardableResult public mutating func handle(_ key: Key, rows: [Row], projects: [Project] = [], defaultOpen: Bool = false) -> Row? {
        guard let row = highlighted(in: rows), let index = rows.firstIndex(of: row) else { return nil }
        selection = row
        switch key {
        case .up: selection = rows[max(0, index - 1)]
        case .down: selection = rows[min(rows.count - 1, index + 1)]
        case .left:
            switch row {
            case .project(let id): expansion[id] = false
            case .session(let project, _): selection = .project(project)
            case .command: break
            }
        case .right:
            if case .command = row { return row }
            if case .project(let id) = row {
                if isExpanded(id, defaultOpen: defaultOpen),
                   let first = projects.first(where: { $0.id == id })?.sessions.first {
                    selection = .session(project: id, id: first)
                } else {
                    expansion[id] = true
                }
            }
        case .confirm:
            if case .project(let id) = row { toggle(id, defaultOpen: defaultOpen) }
            else { return row }
        }
        return nil
    }
}
