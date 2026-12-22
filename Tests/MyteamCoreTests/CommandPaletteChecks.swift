import MyteamCore

func checkCommandPalette() {
    typealias Navigation = CommandPaletteNavigation
    var nav = Navigation()
    let commands: [Navigation.Row] = [.command("find"), .command("model"), .command("help")]
    precondition(nav.highlighted(in: commands) == .command("find"))
    nav.handle(.down, rows: commands)
    precondition(nav.highlighted(in: commands) == .command("model"))
    precondition(nav.handle(.confirm, rows: commands) == .command("model"))
    nav.handle(.up, rows: commands)
    nav.handle(.up, rows: commands)
    precondition(nav.handle(.right, rows: commands) == .command("find"))
    nav = Navigation()
    let projects: [Navigation.Project] = [.init(id: "a", sessions: ["1", "2"]), .init(id: "b", sessions: ["3"])]
    func rows(_ n: Navigation, open: Bool = false) -> [Navigation.Row] { n.visibleRows(projects, defaultOpen: open) }
    precondition(rows(nav) == [.project("a"), .project("b")])
    nav.handle(.right, rows: rows(nav), projects: projects)
    precondition(rows(nav) == [.project("a"), .session(project: "a", id: "1"), .session(project: "a", id: "2"), .project("b")])
    nav.handle(.right, rows: rows(nav), projects: projects)
    precondition(nav.highlighted(in: rows(nav)) == .session(project: "a", id: "1"))
    nav.handle(.down, rows: rows(nav), projects: projects)
    precondition(nav.handle(.confirm, rows: rows(nav), projects: projects) == .session(project: "a", id: "2"))
    nav.handle(.left, rows: rows(nav), projects: projects)
    precondition(nav.highlighted(in: rows(nav)) == .project("a"))
    nav.handle(.left, rows: rows(nav), projects: projects)
    precondition(rows(nav) == [.project("a"), .project("b")])
    nav.handle(.down, rows: rows(nav), projects: projects)
    precondition(nav.handle(.confirm, rows: rows(nav), projects: projects) == nil)
    precondition(rows(nav).last == .session(project: "b", id: "3"))
    nav = Navigation()
    nav.handle(.left, rows: rows(nav, open: true), projects: projects, defaultOpen: true)
    precondition(!rows(nav, open: true).contains(.session(project: "a", id: "1")))
    precondition(rows(nav, open: true).contains(.session(project: "b", id: "3")))
    precondition(nav.highlighted(in: [.project("b")]) == .project("b"))
    precondition(nav.handle(.confirm, rows: []) == nil)
    nav.dismiss()
    precondition(nav.dismissed && !Navigation().dismissed)
    print("Command palette keyboard navigation: OK")
}
