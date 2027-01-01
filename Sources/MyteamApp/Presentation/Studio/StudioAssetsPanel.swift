import SwiftUI
import MyteamCore
import MyteamStudio

struct StudioAssetsPanel: View {
    @Bindable var studio: StudioSession

    var body: some View {
        let allAssets = studio.materials.catalog(in: studio.host.business.campaigns ?? [])
        if studio.assetFilter == "全部" || studio.assetFilter == "项目" { StudioPromoShelf(studio: studio) }
        HStack {
            Picker("筛选",selection:$studio.assetFilter) {
                Text("全部").tag("全部")
                Text("成片").tag("成片")
                Text("原素材").tag("原素材")
                Text("参考").tag("参考")
                Text("配音").tag("配音")
                Text("项目").tag("项目")
            }.pickerStyle(.menu).labelsHidden().fixedSize()
            Spacer()
            if !allAssets.isEmpty { Button("打开文件夹") { NSWorkspace.shared.open(studio.library.folder) }.buttonStyle(.link) }
            if !studio.frozen { Button("导入素材") { studio.choose(nil) }.buttonStyle(SoftButton(strong:true)) }
        }
        let rows = studio.assetFilter == "项目" ? [] : studio.materials.filtered(studio.assetFilter, in: allAssets)
        if rows.isEmpty && studio.assetFilter != "项目" { ContentUnavailableView("这里还没有素材",systemImage:"photo.on.rectangle",description:Text("导入的图片、视频、参考片和每次导出的成片都会保留在这里。")).frame(height:300) }
        LazyVGrid(columns:[GridItem(.adaptive(minimum:204))],spacing:14) {
            ForEach(rows) { item in
                let file = studio.library.url(item)
                VStack(alignment:.leading,spacing:9) {
                    Button { NSWorkspace.shared.open(file) } label: { StudioThumbnail(file:file,isImage:item.kind == .image) }.buttonStyle(.plain)
                    Text(item.name).lineLimit(1).truncationMode(.middle).fontWeight(.medium)
                    HStack {
                        Text(item.kind.rawValue + " · " + dayText(item.created)).foregroundStyle(Palette.fine).scaledFont(.caption)
                        Spacer()
                        if !studio.frozen {
                            Button(item.kind == .film ? "选作成片" : "使用") {
                                do { try studio.attach([item]); studio.tab = .edit } catch { studio.status = error.localizedDescription }
                            }
                        }
                    }
                }.padding(10).background(Palette.page,in:RoundedRectangle(cornerRadius:10))
            }
        }
        if studio.frozen { Text("当前为已发布内容。要复用素材，请先点「新建作品」。") }
    }
}
