import SwiftUI
import Observation
import MyteamCore
import MyteamDesktop

/// `/desktop`: one saved computer's live screen, full width, driven by the owner (VNC or the paired stream).
@MainActor @Observable final class RemoteDesktopMode {
    let session: DesktopSession
    private(set) var profile: DesktopProfile?
    /// Benchmarks and checks: open a card without starting SSH or VNC.
    @ObservationIgnored static var offline = false

    init(session: DesktopSession = DesktopSession()) { self.session = session }

    /// `/desktop`, `/desktop 4090`. Nil when the draft is something else.
    static func command(_ draft: String) -> String? {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.lowercased() == "/desktop" || text.lowercased().hasPrefix("/desktop ") else { return nil }
        return String(text.dropFirst(8)).trimmingCharacters(in: .whitespaces)
    }

    static var profiles: [DesktopProfile] {
        DesktopPanel.fixture ?? UserDefaults.standard.data(forKey: "myteam.desktop.profiles.v1")
            .flatMap { try? JSONDecoder().decode([DesktopProfile].self, from: $0) } ?? []
    }
    /// The one computer a query names, or nil to show the picker.
    static func match(_ query: String, in list: [DesktopProfile]) -> DesktopProfile? {
        guard !query.isEmpty else { return list.count == 1 ? list.first : nil }
        let hits = list.filter { $0.name.localizedCaseInsensitiveContains(query) || $0.host == query }
        return hits.count == 1 ? hits.first : nil
    }

    func open(_ chosen: DesktopProfile) {
        close()
        profile = chosen
        if !Self.offline { session.reconnect(chosen, mode: DesktopTransport.load(chosen), localPointer: false) }
    }
    func close() {
        session.disconnect()
        profile = nil
    }
}

extension AppStore {
    /// `/desktop [名称]` opens the viewer; the same command closes it.
    func toggleRemoteDesktop(_ query: String) {
        if let open = remoteDesktop {
            open.close()
            remoteDesktop = nil
            return
        }
        let mode = RemoteDesktopMode()
        remoteDesktop = mode
        if let target = RemoteDesktopMode.match(query, in: RemoteDesktopMode.profiles) { mode.open(target) }
    }
    func closeRemoteDesktop() {
        remoteDesktop?.close()
        remoteDesktop = nil
    }
}

/// The picker, then the remote screen across the whole workspace.
struct RemoteDesktopPage: View {
    let store: AppStore
    let mode: RemoteDesktopMode

    var body: some View {
        Group {
            if let profile = mode.profile { screen(profile) } else { picker }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.canvas)
    }

    private var picker: some View {
        let list = RemoteDesktopMode.profiles
        return VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("远程桌面 · 选一台电脑").scaledFont(.title3.weight(.semibold))
                Spacer()
                Button("关闭") { store.closeRemoteDesktop() }.buttonStyle(SoftButton())
            }
            if list.isEmpty {
                Text("还没有电脑。请先在「设备管理」页添加并配对。").foregroundStyle(Palette.fine)
            }
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(list) { profile in
                        Button { mode.open(profile) } label: {
                            HStack {
                                Image(systemName: "desktopcomputer")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(title(profile)).fontWeight(.medium)
                                    Text("\(profile.user)@\(profile.host)").scaledFont(.caption).foregroundStyle(Palette.fine)
                                }
                                Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(Palette.fine)
                            }
                            .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                            .background(Palette.page, in: RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(24).frame(maxWidth: 620).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    private func screen(_ profile: DesktopProfile) -> some View {
        let session = mode.session
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "desktopcomputer")
                Text(title(profile)).fontWeight(.semibold)
                if !session.videoLabel.isEmpty { Text(session.videoLabel).scaledFont(.caption).foregroundStyle(Palette.fine) }
                Spacer()
                if session.control {
                    Button("交还") { session.releaseControl() }.buttonStyle(SoftButton())
                } else {
                    Button("操作") { session.takeControl() }.buttonStyle(SoftButton())
                        .disabled(session.frame == nil || !session.mayControl)
                }
                Button("重新连接") { mode.open(profile) }.buttonStyle(SoftButton())
                Button { store.closeRemoteDesktop() } label: { Image(systemName: "xmark") }
                    .buttonStyle(.borderless).help("关闭远程桌面")
            }
            .padding(.horizontal, 12).padding(.vertical, 8)
            Divider()
            ZStack {
                Color.black
                if let image = session.frame {
                    DesktopViewport(session: session, frame: image, control: session.control)
                } else if let error = session.error {
                    notice(error, profile)
                } else if session.connecting || RemoteDesktopMode.offline {
                    VStack(spacing: 12) {
                        ProgressView().controlSize(.small)
                        Text(session.phase.isEmpty ? "正在连接…" : session.phase).foregroundStyle(.white.opacity(0.8))
                    }
                } else {
                    // No saved desktop password yet: the 电脑 page asks for it once.
                    notice("这台电脑还没有保存登录信息。请在「设备管理」页连接一次并保存密码。", profile)
                }
            }
            HStack {
                if session.frame != nil && !session.mayControl {
                    Label("远端只允许查看。请在「设备管理」页用配对直连，并确认远端装了 libXtst。", systemImage: "eye")
                        .foregroundStyle(.orange)
                } else if session.control {
                    Text("你在操作远程电脑。按 Esc 交还。")
                } else {
                    Text("点「操作」后，鼠标和键盘发到远程电脑。")
                }
                Spacer()
            }
            .scaledFont(.caption).foregroundStyle(Palette.fine).padding(.horizontal, 12).padding(.vertical, 7)
        }
    }

    private func notice(_ text: String, _ profile: DesktopProfile) -> some View {
        VStack(spacing: 10) {
            Text(text).foregroundStyle(.white).multilineTextAlignment(.center)
            HStack {
                Button("重新连接") { mode.open(profile) }.buttonStyle(SoftButton())
                Button("打开「设备管理」页") { store.closeRemoteDesktop(); store.openDesktop() }.buttonStyle(SoftButton())
            }
        }.padding(30)
    }

    private func title(_ profile: DesktopProfile) -> String { profile.name.isEmpty ? profile.host : profile.name }
}
