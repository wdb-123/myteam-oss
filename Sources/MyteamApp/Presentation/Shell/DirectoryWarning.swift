import SwiftUI
import MyteamCore

struct DirectoryWarning: View {
    let path: String
    @State private var warning: String?

    var body: some View {
        VStack(alignment: .leading) {
            if let warning {
                Label(warning, systemImage: "exclamationmark.triangle")
                    .scaledFont(.callout).foregroundStyle(Palette.ink)
            }
        }.task(id: path) {
            let directory = path
            let message = await Task.detached(priority: .utility) { ProjectContext.directoryWarning(directory) }.value
            if !Task.isCancelled { warning = message }
        }
    }
}
