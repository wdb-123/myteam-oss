import SwiftUI
import MyteamCore
import MyteamStudio

extension StudioSession {
    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "关联"
        panel.message = "选择项目文件夹。宣发中心会扫描其中的 宣传片/、promo/、marketing/ 和 website/assets/。"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        linkFolder(url)
    }
}

/// Grouped menu entries, newest work first.
private struct PromoMenuItems: View {
    let works: [PromoWork]
    let roles: [PromoFile.Role]
    let pick: (PromoFile) -> Void
    var body: some View {
        ForEach(works) { work in
            let files = work.files.filter { roles.contains($0.role) }
            if !files.isEmpty {
                Section(work.name) {
                    ForEach(files) { file in
                        Button([file.version, file.name].filter { !$0.isEmpty }.joined(separator: " · ")) { pick(file) }
                    }
                }
            }
        }
    }
}

/// Reference style, script, narration and storyboard straight from the project, in one menu.
struct StudioPromoBar: View {
    @Bindable var studio: StudioSession

    @ViewBuilder private func group(_ title: String, _ icon: String, _ roles: [PromoFile.Role], pick: @escaping (PromoFile) -> Void) -> some View {
        let count = studio.promoFiles.filter { roles.contains($0.role) }.count
        if count > 0 {
            Menu {
                PromoMenuItems(works: studio.promo, roles: roles, pick: pick)
            } label: { Label("\(title)（\(count)）", systemImage: icon) }
        }
    }

    var body: some View {
        HStack(spacing: 14) {
            if studio.promo.isEmpty {
                if studio.promoScanned { Button("关联项目文件夹") { studio.chooseFolder() }.buttonStyle(.link) }
                else { ProgressView().controlSize(.small) }
            } else {
                Menu {
                    group("参考风格", "film", [.film, .clip]) { studio.usePromo($0, as: .reference) }
                    group("脚本与文案", "doc.text", [.script, .caption]) { studio.quote($0) }
                    group("配音", "waveform", [.voice]) { studio.usePromo($0, as: .voice) }
                    group("分镜", "rectangle.split.3x1", [.storyboard]) { studio.usePromo($0, as: .image) }
                    group("画面素材", "photo.on.rectangle", [.clip, .film, .image, .cover]) { file in
                        studio.usePromo(file, as: file.isVideo ? .video : .image)
                    }
                } label: { Label("引用项目素材", systemImage: "folder") }.menuStyle(.borderlessButton).fixedSize()
                Text("\(studio.promo.count) 个作品 · \(studio.promoFiles.count) 份文件").foregroundStyle(Palette.fine)
            }
            Spacer()
        }.scaledFont(.callout).foregroundStyle(Palette.ink)
    }
}

/// Everything the project already made, grouped by work and version.
struct StudioPromoShelf: View {
    @Bindable var studio: StudioSession
    @State private var collapsed = Set<String>()

    var body: some View {
        HStack {
            Text("项目宣传素材").scaledFont(.headline)
            Text(studio.promoFolders.map(\.lastPathComponent).joined(separator: "、")).foregroundStyle(Palette.fine).lineLimit(1)
            Spacer()
            Menu {
                Button("关联文件夹…") { studio.chooseFolder() }
                Button("重新扫描") { Task { await studio.rescanPromo() } }
            } label: { Image(systemName: "ellipsis.circle") }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
        }
        if studio.promoScanned && studio.promo.isEmpty {
            Text("没有在项目的 宣传片/、promo/、marketing/、website/assets/ 中找到成片、脚本、配音或分镜。新文件放进去后约一分钟内自动收录。")
                .foregroundStyle(Palette.fine).padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(Palette.canvas, in: RoundedRectangle(cornerRadius: 10))
        }
        ForEach(studio.promo) { work in
            let open = !collapsed.contains(work.id)
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    if open { collapsed.insert(work.id) } else { collapsed.remove(work.id) }
                } label: {
                    HStack {
                        Image(systemName: open ? "chevron.down" : "chevron.right").frame(width: 12)
                        Text(work.name).fontWeight(.semibold)
                        Text(summary(work)).foregroundStyle(Palette.fine)
                        Spacer()
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain)
                if open {
                    ForEach(work.versions) { version in
                        if !version.name.isEmpty || work.versions.count > 1 {
                            Text(version.name.isEmpty ? "通用文件" : version.name).scaledFont(.caption).foregroundStyle(Palette.fine)
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 172))], spacing: 12) {
                            ForEach(version.files) { PromoCard(studio: studio, file: $0) }
                        }
                    }
                }
            }.padding(12).background(Palette.page, in: RoundedRectangle(cornerRadius: 12))
        }
        Divider().padding(.vertical, 4)
    }

    private func summary(_ work: PromoWork) -> String {
        let roles: [PromoFile.Role] = [.film, .script, .caption, .voice, .storyboard]
        return roles.compactMap { role in
            let n = work.files.filter { $0.role == role }.count
            return n == 0 ? nil : "\(role.rawValue) \(n)"
        }.joined(separator: " · ")
    }
}

private struct PromoCard: View {
    @Bindable var studio: StudioSession
    let file: PromoFile

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Button { NSWorkspace.shared.open(file.url) } label: {
                if file.isVideo || file.isImage { StudioThumbnail(file: file.url, isImage: file.isImage) }
                else {
                    Image(systemName: file.isText ? "doc.text" : "waveform").scaledFont(.system(size: 28)).foregroundStyle(.white)
                        .frame(maxWidth: .infinity).frame(height: 110)
                        .background(Color.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 8))
                }
            }.buttonStyle(.plain).help(file.url.path)
            Text(file.name).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
            HStack {
                Text(file.role.rawValue + " · " + dayText(file.modified)).scaledFont(.caption).foregroundStyle(Palette.fine)
                Spacer()
                Menu("使用") { actions }.menuStyle(.borderlessButton).fixedSize().disabled(studio.frozen)
            }
        }.padding(8).background(Palette.canvas.opacity(0.6), in: RoundedRectangle(cornerRadius: 9))
    }

    @ViewBuilder private var actions: some View {
        switch file.role {
        case .film, .clip:
            if file.url.pathExtension.lowercased() == "mp4" { Button("选作成片") { go { studio.usePromo(file, as: .film) } } }
            Button("作为参考风格") { go { studio.usePromo(file, as: .reference) } }
            Button("作为剪辑素材") { go { studio.usePromo(file, as: .video) } }
        case .voice, .music: Button("用作成片配音") { go { studio.usePromo(file, as: .voice) } }
        case .script, .caption: Button(file.role == .caption ? "引用为发布文案" : "引用为脚本") { go { studio.quote(file) } }
        case .storyboard, .cover, .image: Button("作为画面素材") { go { studio.usePromo(file, as: .image) } }
        }
        Divider()
        Button("在访达显示") { NSWorkspace.shared.activateFileViewerSelecting([file.url]) }
    }

    private func go(_ action: () -> Void) {
        action()
        studio.tab = .edit
    }
}
