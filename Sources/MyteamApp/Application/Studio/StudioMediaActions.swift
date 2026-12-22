import MyteamAssets
import Foundation
import MyteamCore

extension StudioSession {
    var film: StudioAsset? { materials.film }
    var inputs: [StudioAsset] { materials.inputs }
    var reference: StudioAsset? { materials.reference }
    var voice: StudioAsset? { materials.voice }

    func reloadFilm() {
        video = film.map { library.url($0) }.flatMap { FileManager.default.fileExists(atPath: $0.path) ? $0 : nil }
    }

    func importFiles(_ urls: [URL], as kind: StudioAsset.Kind?) {
        guard kind != nil || inputs.count+urls.count <= 12 else { status = "最多 12 份素材。"; return }
        run("正在存入本机素材库…") { [self] in
            let items = try await library.importing(urls,owner:draft.id,as:kind)
            try attach(items)
        }
    }

    func attach(_ items: [StudioAsset]) throws {
        try save(materials.attaching(items))
        reloadFilm()
        status = "已保存到本机素材库。"
    }

    func remove(_ item:StudioAsset) {
        draft = materials.removing(item)
        status = "已从当前剪辑中移除，素材库仍保留。"
    }
}
