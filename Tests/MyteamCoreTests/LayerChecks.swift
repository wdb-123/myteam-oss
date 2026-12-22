import Foundation
import MyteamCore
import MyteamNavigation
import MyteamSQLite

@MainActor func checkWorkspaceRouter() {
    let router = WorkspaceRouter()
    expect(router.showingChat && router.onDesk, "default chat route")
    for destination in Page.allCases {
        router.select(destination)
        router.openBoard(.library(nil))
        expect(router.activePage == nil && router.showingLibrary && !router.onDesk, "board covers the selected page")
        router.openBoard(.library(.xdec))
        expect(!router.showingLibrary && router.page == destination, "filtered library is transient")
        router.select(destination)
        expect(router.activePage == destination && router.fileBoard == nil, "reselecting a page dismisses the board")
    }
    router.select(.desk)
    router.openBoard(.run(UUID()))
    expect(!router.showingChat && !router.showingLibrary, "report covers the chat")
    router.select(.desk)
    expect(router.showingChat, "desk tab reopens chat")
    router.openDesktop(for: .xdec)
    expect(router.desktopMember == .xdec && router.activePage == .desktops, "member desktop")
    router.select(.desktops)
    expect(router.desktopMember == nil, "generic desktop clears previous member")
    let project = UUID()
    let opened = router.openStudio(project: project, member: nil, busy: false)
    let instance = router.studio.id
    router.openBoard(.library(nil))
    let switched = router.openStudio(project: nil, member: .xdec, busy: true)
    expect(opened && !switched && router.activePage == .studio && router.studio.id == instance &&
           router.studio.project == project, "busy studio returns to the original owner")
}

@MainActor func checkSQLiteLayer() throws {
    let folder = try makeDatabaseTestFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let url = folder.appendingPathComponent("connection.sqlite3")
    let db = try SQLiteConnection(url: url, failure: ClientError.init)
    try db.sql("CREATE TABLE items(id INTEGER PRIMARY KEY, value TEXT)")
    do {
        try db.transaction {
            try db.sql("INSERT INTO items VALUES(1, ?)", ["rollback"])
            try db.sql("INSERT INTO items VALUES(1, NULL)")
        }
        fatalError("constraint violation was ignored")
    } catch is ClientError {}
    let count = try db.first("SELECT count(*) FROM items")
    expect(count == "0", "transaction rolled back")
    let value = "客户\u{0}记录"
    try db.transaction { try db.sql("INSERT INTO items VALUES(1, ?), (2, ?)", [value, nil]) }
    let text = try db.first("SELECT value FROM items WHERE id=1")
    let nulls = try db.first("SELECT count(*) FROM items WHERE value IS NULL")
    expect(text == value && nulls == "1", "UTF-8 and NULL survive rollback and reuse")
    do {
        try db.sql("INSERT INTO items VALUES(3, ?)")
        fatalError("parameter mismatch was ignored")
    } catch is ClientError {}
    try db.sql("PRAGMA user_version=999")
    do {
        _ = try TeamDatabase(url: url)
        fatalError("future schema was opened")
    } catch is ClientError {}
    let schema = try db.first("SELECT count(*) FROM sqlite_master WHERE name='settings'")
    expect(schema == "0", "unsupported schema is rejected before creating team tables")
}
