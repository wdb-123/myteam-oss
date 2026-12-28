import Foundation
import MyteamCore
import MyteamNavigation
import MyteamStudio

extension LaunchMyteam {
    @MainActor static func verifyStudioSession(in folder: URL) async {
        let file = folder.appendingPathComponent("studio-session.sqlite3")
        let store = AppStore(storage: file)
        store.switchMode(true)
        store.draft = "保留群聊草稿"
        let library = StudioLibrary(folder: folder.appendingPathComponent("library"))
        let session = StudioSession(host: store, target: StudioTarget(), start: .edit, library: library)
        precondition(session.member == nil)
        var form = newMember("市场")
        form.directory = folder.resolvingSymlinksInPath().path
        let author = try! store.saveEmployee(form)
        precondition(session.member == author)
        let assigned = StudioSession(host: store, target: StudioTarget(member: author), start: .edit, library: library)
        store.toggleCache(author)
        precondition(session.member == nil && assigned.member == author)
        session.updateBrief("横屏 12 秒开场")
        session.use("标题：样片\n文案：示例")
        let id = session.draft.id
        let image = StudioAsset(kind: .image, name: "test.png", owner: id)
        try! session.attach([image])
        for tab in StudioSession.Tab.allCases {
            session.select(tab)
            precondition(session.tab == tab && session.draft.id == id && session.inputs == [image])
        }
        session.selection.chosen = [.youtube]
        session.key = "test-only"
        session.profile = "demo"
        session.leavePage()
        precondition(session.key.isEmpty && session.profile.isEmpty)
        precondition(store.draft == "保留群聊草稿")
        await store.waitForSaves()
        let next = AppStore(storage: file)
        let resumed = StudioSession(host: next, target: StudioTarget(), start: .edit, library: library)
        precondition(resumed.draft.id == id && resumed.draft.title == "样片" && resumed.inputs == [image])
        precondition(resumed.settings.duration == 12 && !resumed.settings.vertical)
        precondition(resumed.selection.chosen.isEmpty && resumed.draft.releases.isEmpty)
        session.switchTo(Campaign())
        precondition(session.draft.id != id && session.inputs.isEmpty && session.selection.chosen.isEmpty)
        print("PASS: studio tabs share the draft, isolated chat, private input cleanup and campaign reopen")
    }
}
