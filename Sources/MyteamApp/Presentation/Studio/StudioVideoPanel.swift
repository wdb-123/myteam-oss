import SwiftUI
import MyteamCore
import MyteamStudio
@preconcurrency import AVKit

struct StudioVideoPanel: View {
    @Bindable var studio: StudioSession
    let player: AVPlayer?

    var body: some View {
        if studio.frozen {
            HStack {
                Text("这条作品已有发布记录。").foregroundStyle(Palette.fine)
                Spacer()
                Button("复制为新稿") {
                    studio.switchTo(VideoSettings.copy(of: studio.draft))
                }
            }
        }
        VStack(alignment:.leading,spacing:12) {
            ZStack(alignment:.topLeading) {
                if studio.brief.isEmpty { Text("想做一条什么视频？\n例如：剪一条 30 秒新品演示，先展示效果，再讲三个亮点。")
                    .scaledFont(.system(size:15)).foregroundStyle(Palette.fine.opacity(0.75)).padding(.horizontal,6).padding(.top,4) }
                TextEditor(text:Binding(get:{ studio.draft.brief ?? "" },set:{ value in
                    studio.updateBrief(value)
                }))
                    .scaledFont(.system(size:15)).frame(height:78).scrollContentBackground(.hidden)
            }
            HStack(spacing:14) {
                Menu {
                    Button { studio.choose(nil) } label: { Label("图片或视频",systemImage:"plus.circle.fill") }
                    Button { studio.choose(.reference) } label: { Label("参考视频",systemImage:"film") }
                    Button { studio.select(.library) } label: { Label("从库中选",systemImage:"square.grid.2x2") }
                    Button { studio.choose(.film) } label: { Label("已有 MP4，直接作为成片",systemImage:"film.stack") }
                } label: {
                    Label("添加素材",systemImage:"plus.circle")
                }.menuStyle(.borderlessButton).fixedSize()
                StudioPromoBar(studio: studio)
                Text("\(studio.inputs.count) / 12").foregroundStyle(Palette.fine)
            }.buttonStyle(.plain).foregroundStyle(Palette.ink)
            sourceChips
            Divider()
            HStack {
                Picker("",selection:$studio.settings.cloud) {
                    Text("本机选镜").tag(false)
                    if studio.member != nil { Text("市场 AI 编排").tag(true) }
                }.labelsHidden().frame(width:140)
                Picker("",selection:$studio.settings.duration) { ForEach([12,30,60],id:\.self) { Text("\($0) 秒").tag($0) } }.labelsHidden().frame(width:85)
                Picker("",selection:$studio.settings.vertical) { Text("9:16 竖屏").tag(true); Text("16:9 横屏").tag(false) }.labelsHidden().frame(width:106)
                Spacer()
                Button { studio.cut() } label: { Label(studio.inputs.isEmpty ? "生成分镜样片" : "智能剪辑",systemImage:"wand.and.stars") }
                    .buttonStyle(SoftButton(strong:true)).disabled(studio.brief.isEmpty && studio.inputs.isEmpty)
            }
        }.padding(16).background(Palette.page,in:RoundedRectangle(cornerRadius:15))
            .overlay(RoundedRectangle(cornerRadius:15).stroke(Palette.ink.opacity(0.22))).disabled(studio.frozen)
        HStack {
            Text("成片预览").scaledFont(.headline)
            Spacer()
            if let video = studio.video { Button("在访达显示") { NSWorkspace.shared.activateFileViewerSelecting([video]) } }
        }
        if let player {
            VideoPlayer(player:player).frame(height:208).clipShape(RoundedRectangle(cornerRadius:12))
            StoryboardStrip(studio: studio)
        }
        else {
            HStack(spacing:15) {
                Image(systemName:"play.rectangle").scaledFont(.system(size:30)).foregroundStyle(Palette.fine)
                VStack(alignment:.leading,spacing:5) {
                    Text(studio.promoMatching(.film).isEmpty ? "生成后自动存入素材库" : "项目里已有 \(studio.promoMatching(.film).count) 条成片，可在「素材与成片」选用").fontWeight(.medium)
                    Text("只有文字时制作动态文字分镜。有素材时按参考风格选镜；选了配音就用配音替换原声。").foregroundStyle(Palette.fine)
                }
            }.padding(22).frame(maxWidth:.infinity,alignment:.leading).background(Palette.canvas,in:RoundedRectangle(cornerRadius:12))
        }
        DisclosureGroup("脚本与发布文案",isExpanded:$studio.writing) {
            VStack(alignment:.leading,spacing:8) {
                TextField("作品标题",text:$studio.draft.title).textFieldStyle(.roundedBorder)
                Text("发布文案"); textArea($studio.draft.caption,height:76)
                HStack {
                    Text("脚本与分镜")
                    Spacer()
                    Button("请市场写稿") { studio.ask() }.disabled(studio.member == nil || !studio.titled)
                    Menu("导入回复") {
                        if let project = studio.host.projects.first(where:{ $0.id == studio.draft.project }),
                           let result = project.steps.first(where:{ $0.work == .content && $0.status == .done })?.result {
                            Button("项目宣发稿") { studio.use(result) }
                        }
                        ForEach(studio.replies,id:\.self) { line in Button(String(line.prefix(26))) { studio.use(line) } }
                    }.fixedSize()
                }
                textArea($studio.draft.script,height:112)
            }.disabled(studio.frozen).padding(10)
        }
    }

    private func textArea(_ value: Binding<String>,height:CGFloat) -> some View {
        TextEditor(text:value).scaledFont(.body).scrollContentBackground(.hidden).padding(6).frame(height:height)
            .background(Palette.page.opacity(0.65),in:RoundedRectangle(cornerRadius:6))
            .overlay(RoundedRectangle(cornerRadius:6).stroke(Palette.rule.opacity(0.5)))
    }

    @ViewBuilder private var sourceChips: some View {
        let items = studio.inputs + [studio.reference, studio.voice].compactMap { $0 }
        if !items.isEmpty {
            ScrollView(.horizontal) {
                HStack {
                    ForEach(items) { item in
                        let label = [.reference, .voice].contains(item.kind) ? item.kind.rawValue + " · " + item.name : item.name
                        HStack {
                            Text(label).lineLimit(1).truncationMode(.middle).frame(maxWidth: 130)
                            Button { studio.remove(item) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain)
                        }.padding(7).background(Palette.canvas, in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
        }
    }
}

/// The last cut, shot by shot. Drag a shot onto another to put it first and re-export in that order.
private struct StoryboardStrip: View {
    @Bindable var studio: StudioSession

    var body: some View {
        let shots = studio.storyboard
        if !shots.isEmpty {
            ScrollView(.horizontal) {
                HStack(spacing:8) {
                    ForEach(Array(shots.enumerated()), id: \.element.shot.id) { index, item in
                        VStack(alignment:.leading,spacing:4) {
                            StudioThumbnail(file: studio.library.url(item.asset), isImage: item.asset.kind == .image, height: 60)
                                .frame(width:96)
                            Text("\(index + 1) · " + String(format: "%.1f 秒", item.shot.seconds))
                                .scaledFont(.caption).foregroundStyle(Palette.fine).monospacedDigit()
                        }
                        .help(item.asset.name)
                        .draggable(item.shot.id.uuidString)
                        .dropDestination(for: String.self) { ids, _ in
                            guard !studio.frozen, !studio.busy, let id = ids.first.flatMap(UUID.init(uuidString:)) else { return false }
                            studio.move(id, before: item.shot.id)
                            return true
                        }
                    }
                }.padding(.vertical,2)
            }.help("拖动镜头调整顺序，会按新顺序重新导出")
        }
    }
}
