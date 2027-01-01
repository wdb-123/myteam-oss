import MyteamDevices
import MyteamNavigation
import AppKit
import SwiftUI
import MyteamCore

@main
struct LaunchMyteam {
    @MainActor static func main() async {
        let args = CommandLine.arguments
        if ProcessInfo.processInfo.environment["MYTEAM_DESKTOP_LOGIN"] != nil,
           ProcessInfo.processInfo.environment["SSH_ASKPASS"] == Bundle.main.executablePath {
            desktopPasswordPrompt()
            return
        }
        // Checks and renders must never reach the user's real computers.
        if args.dropFirst().contains(where: { $0.hasPrefix("--") }) { DesktopThumbnails.live = false }
        if args.count == 2, ["--verify-channel-vault","--migrate-channel-vault"].contains(args[1]) {
            do {
                if args[1] == "--verify-channel-vault" {
                    try ChannelVault.selfTest()
                    print("PASS: synthetic Keychain round trip, update and removal")
                } else {
                    let count = try SocialUpload.migrate()
                    print("Verified channel migrations: \(count)")
                }
            } catch { print("Channel vault: " + error.localizedDescription); exit(1) }
            return
        }
        if args.count == 2, args[1] == "--verify-cage" {
            guard let runtime = CageRuntime.locate() else { print("Cage not installed"); exit(2) }
            do {
                let state = try await runtime.inspect()
                print("Cage", state.version, "step", state.step, "virtualization", state.virtualization,
                      "unlocked", state.unlocked, "guest", state.guest, "network", state.online)
            } catch { print(error.localizedDescription); exit(1) }
            return
        }
        #if DEBUG
        if args.count == 6, args[1] == "--verify-real-skill" {
            // Real AI and quota, on a copied database: ask for a method, approve it, use it.
            let failed = await checkRealSkill(URL(fileURLWithPath: args[2]), folder: args[3], wish: args[4], task: args[5])
            exit(failed ? 1 : 0)
        } else if args.count == 5, args[1] == "--verify-real-team" {
            // Real AI and quota, on a copied database and a folder made for the check.
            let failed = await checkRealTeam(URL(fileURLWithPath: args[2]), folder: args[3], task: args[4])
            exit(failed ? 1 : 0)
        }
        #endif
        if args.dropFirst().first == "--verify-overseas" {
            do { try await verifyOverseas(args) }
            catch { print("Overseas check failed: " + error.localizedDescription); exit(1) }
            return
        }
        if args.dropFirst().first == "--verify-paste" {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Myteam-paste-\(UUID())")
            defer { try? FileManager.default.removeItem(at:dir) }
            let store = DemoStore(storage:dir.appendingPathComponent("test.sqlite3"))
            store.draft = "@小林 查看项目入口"
            await verifyPaste(store)
            print("PASS: Cmd-V PNG, menu TIFF, unchanged draft, text fallback")
        } else if args.count == 2, args[1] == "--list-agent-models" {
            let directory = ModelDirectory()
            await directory.refresh()
            for engine in Engine.allCases {
                if let rows = directory.rows[engine] {
                    print(engine.rawValue, rows.count, "默认", rows.filter(\.isDefault).map(\.id),
                          "当前", rows.filter(\.isCurrent).map(\.id), "示例", rows.prefix(3).map(\.id))
                } else {
                    print(engine.rawValue, directory.errors[engine] ?? "未返回模型")
                }
            }
        } else if args.dropFirst().first == "--verify-workbench" {
            await AgentClient.$offlineFixture.withValue(true) { await verifyWorkbench() }
        } else if args.count == 3, args[1].hasPrefix("--render-studio") {
            renderDemo(to:URL(fileURLWithPath:args[2]),mode:args[1])
        } else if args.count == 3, args[1] == "--render-pages" {
            PageBenchmark.run(copy: URL(fileURLWithPath: args[2]))
        } else if args.count == 3, args[1] == "--render-replies" {
            ReplyBenchmark.run(copy: URL(fileURLWithPath: args[2]))
        } else if args.count == 3, args[1] == "--render-stress" {
            stressChat(URL(fileURLWithPath: args[2]))
        } else if args.count == 3, args[1] == "--render-live" {
            workingChat(URL(fileURLWithPath: args[2]))
        } else if args.count == 4, args[1] == "--render-rails", args[2] == "optimized" {
            RailBenchmark.run(database: URL(fileURLWithPath: args[3]))
        } else if args.count == 2, args[1] == "--verify-vault-keys" {
            let good = VaultKeys.check()
            print(good ? "PASS: keychain entry stored, replaced and removed" : "FAILED")
            exit(good ? 0 : 1)
        } else if args.count == 5, args[1] == "--render-copy", let page = Page(rawValue: args[2]) {
            // A copy of a real database: rendering may migrate it.
            renderDemo(to: URL(fileURLWithPath: args[4]), mode: args[1], copy: (URL(fileURLWithPath: args[3]), page))
        } else if args.count == 3, ["--render-demo","--render-agenda","--render-staff","--render-form","--render-secretary","--render-ops","--render-small","--render-reply","--render-attachment","--render-memory","--render-setup","--render-status","--render-routine","--render-member","--render-chat","--render-books","--render-customers","--render-products","--render-supply","--render-voice","--render-skills","--render-projects","--render-project-run","--render-project-new","--render-decide","--render-classic","--render-classic-hire","--render-classic-project","--render-desktops","--render-desktop-pair","--render-remote-desktop"].contains(args[1]) {
            renderDemo(to: URL(fileURLWithPath: args[2]), mode: args[1])
        } else if let mode = args.dropFirst().first, mode.hasPrefix("--render-") || mode.hasPrefix("--verify-") {
            // A mistyped check must never open the real team.
            print("Unknown or incomplete option: \(mode)")
            exit(2)
        } else {
            FreefallDesktop.install()
            MyteamApp.main()
        }
    }
}

@MainActor final class Lifecycle: NSObject, NSApplicationDelegate {
    weak var store: DemoStore?
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store else { return .terminateNow }
        guard store.running else { store.save(); return .terminateNow }
        let alert = NSAlert()
        alert.messageText = "还有任务正在运行"
        alert.informativeText = "退出将停止本次任务和排队项。也可以关闭窗口，让任务继续。"
        alert.addButton(withTitle: "继续运行")
        alert.addButton(withTitle: "停止并退出")
        guard alert.runModal() == .alertSecondButtonReturn else { return .terminateCancel }
        Task {
            await store.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

struct MyteamApp: App {
    @NSApplicationDelegateAdaptor(Lifecycle.self) private var lifecycle
    @State private var store = DemoStore(storage: DemoStore.localFile)
    var body: some Scene {
        WindowGroup("Myteam \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.16.1")", id: "workbench") {
            WorkbenchWindow(store: store)
                .frame(minWidth: 1050, minHeight: 690)
                .preferredColorScheme(.light)
                .onAppear {
                    if lifecycle.store == nil {
                        store.showWholeChat()
                        if store.usesLocalFile {
                            MessageAlerts.connect(store.inbox)
                            Task.detached(priority: .utility) { await UsageReporter.reportLaunch() }
                            RemoteControl.shared.attach(store)
                            // Members hired or rebound by an older version were read-only until granted one by one.
                            store.employees.grantTeamWrite()
                        }
                        if CommandLine.arguments.contains("--enable-hr-skill-watch") { store.enableSkillWatch() }
                    }
                    lifecycle.store = store
                }
                .task { await store.keepTime() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                    Task { await store.keepConversations(atMostEvery: 5) }
                }
        }
        // No title bar text: the left rail carries the name, and 设置 shows the version.
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1440, height: 900)
        .windowResizability(.contentMinSize)
        .commands {
            TextScaleCommands()
            CommandGroup(replacing: .newItem) {}
            CommandGroup(replacing: .help) {
                Button("Myteam 使用说明") { MyteamGuide.open() }
                    .keyboardShortcut("?", modifiers: .command)
                Link("反馈问题", destination: MyteamGuide.feedback)
            }
            // Moving to another Mac or account is rare, so it lives in the File menu rather than on a page.
            CommandGroup(replacing: .importExport) {
                let busy = !store.live || store.running || store.moving != nil || store.restored
                Button("打包带走…") { store.packEverything() }.disabled(busy)
                Button("从迁移包恢复…") { store.unpackEverything() }.disabled(busy)
                Button("换过账号，重新接上对话") { store.reconnectTools() }.disabled(busy)
            }
        }
    }
}
