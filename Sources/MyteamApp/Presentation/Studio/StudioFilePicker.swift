import UniformTypeIdentifiers
import SwiftUI
import MyteamCore

extension StudioSession {
    func choose(_ kind:StudioAsset.Kind?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = kind == .film ? [.mpeg4Movie] : kind == .reference ? [.movie] : [.movie,.image]
        panel.allowsMultipleSelection = kind == nil
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        importFiles(urls, as: kind)
    }
}
