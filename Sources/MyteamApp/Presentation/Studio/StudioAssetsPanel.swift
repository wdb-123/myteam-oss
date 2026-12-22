import SwiftUI
import MyteamCore
import MyteamAssets

struct StudioAssetsPanel: View {
    @Bindable var studio: StudioSession

    var body: some View {
        let allAssets = studio.materials.catalog(in: studio.store.business.campaigns ?? [])
        HStack {
            Picker("",selection:$studio.assetFilter) {
                Text("全部").tag("全部")
                Text("成片").tag("成片")
                Text("原素材").tag("原素材")
                Text("参考").tag("参考")
            }.pickerStyle(.segmented).labelsHidden().frame(width:300)
            Spacer()
            Button("导入素材") { studio.choose(nil) }.disabled(studio.frozen)
            Button("打开文件夹") { NSWorkspace.shared.open(studio.library.folder) }.disabled(allAssets.isEmpty)
        }
        let rows = studio.materials.filtered(studio.assetFilter, in: allAssets)
        if rows.isEmpty { ContentUnavailableView("这里还没有素材",systemImage:"photo.on.rectangle",description:Text("导入的图片、视频、参考片和每次导出的成片都会保留在这里。")).frame(height:300) }
        LazyVGrid(columns:[GridItem(.adaptive(minimum:204))],spacing:14) {
            ForEach(rows) { item in
                let file = studio.library.url(item)
                VStack(alignment:.leading,spacing:9) {
                    Button { NSWorkspace.shared.open(file) } label: { StudioThumbnail(file:file,isImage:item.kind == .image) }.buttonStyle(.plain)
                    Text(item.name).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                    HStack {
                        Text(item.kind.rawValue + " · " + dayText(item.created)).foregroundStyle(Palette.fine).font(.caption)
                        Spacer()
                        Button(item.kind == .film ? "选作成片" : "使用") {
                            do { try studio.attach([item]); studio.tab = .edit } catch { studio.status = error.localizedDescription }
                        }.disabled(studio.frozen)
                    }
                }.padding(10).background(Palette.page,in:RoundedRectangle(cornerRadius:10))
            }
        }
        if studio.frozen { Text("当前为已发布内容。要复用素材，请先点「新建作品」。") }
    }
}
