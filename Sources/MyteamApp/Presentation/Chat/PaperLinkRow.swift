import SwiftUI
import MyteamCore

/// What the chat can do with an arXiv paper. The workbench supplies it; previews leave it out.
struct PaperActions {
    var hasPDF: @MainActor (String) -> Bool
    /// Adds the paper to the library if needed, downloads the original, and opens it.
    var download: @MainActor (String) async throws -> Void
}

private struct PaperActionsKey: EnvironmentKey {
    static let defaultValue: PaperActions? = nil
}

extension EnvironmentValues {
    var paperActions: PaperActions? {
        get { self[PaperActionsKey.self] }
        set { self[PaperActionsKey.self] = newValue }
    }
}

/// A line that only lists a paper's links, such as 「摘要页 · PDF」, becomes buttons.
enum PaperLinkLine {
    /// The arXiv number when every visible character outside the links is a separator.
    static func code(_ text: AttributedString) -> String? {
        var code: String?
        var links = 0
        for run in text.runs {
            let piece = String(text[run.range].characters)
            if let url = run.link {
                guard let id = PaperLink.identifier(url), code == nil || code == id else { return nil }
                code = id
                links += 1
            } else if !piece.allSatisfy({ $0.isWhitespace || "·•|｜、,，/-—:：".contains($0) }) {
                return nil
            }
        }
        return links > 0 ? code : nil
    }
}

struct PaperLinkRow: View {
    let code: String
    let actions: PaperActions
    @State private var working = false
    @State private var problem: String?

    var body: some View {
        let saved = actions.hasPDF(code)
        HStack(spacing: 10) {
            Button {
                guard !working else { return }
                working = true
                problem = nil
                Task { @MainActor in
                    defer { working = false }
                    do { try await actions.download(code) } catch { problem = error.localizedDescription }
                }
            } label: {
                HStack(spacing: 5) {
                    if working { ProgressView().controlSize(.mini) }
                    else { Image(systemName: saved ? "doc.text" : "arrow.down.doc") }
                    Text(working ? "正在下载…" : saved ? "打开原文" : "下载原文")
                }
            }
            .buttonStyle(SoftButton())
            .help(saved ? "在文献中打开已下载的原文" : "把原文 PDF 下载到文献库并打开")
            Button {
                if let url = URL(string: "https://arxiv.org/abs/\(code)") { NSWorkspace.shared.open(url) }
            } label: {
                Label("摘要页", systemImage: "safari")
            }
            .buttonStyle(SoftButton())
            .help("在浏览器打开 arXiv 摘要页")
            if let problem {
                Text(problem).scaledFont(.caption).foregroundStyle(.red).lineLimit(2)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text("arXiv \(code)"))
    }
}

/// Buttons where the workbench can act on papers; the original links elsewhere.
struct PaperLinkSlot<Fallback: View>: View {
    let code: String
    @ViewBuilder let fallback: () -> Fallback
    @Environment(\.paperActions) private var actions

    var body: some View {
        if let actions { PaperLinkRow(code: code, actions: actions) } else { fallback() }
    }
}
