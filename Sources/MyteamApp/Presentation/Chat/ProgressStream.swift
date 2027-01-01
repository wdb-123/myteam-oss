import SwiftUI
import MyteamCore

/// Only the owning live task mounts this view. Use a bounded, plain-text
/// tail so a tool event never needs to reparse the conversation's Markdown.
struct ProgressStream: View {
    let steps: [AgentStep]

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let previous = steps.dropLast().last {
                StepLabel(step: previous, lines: 1).opacity(0.72)
            }
            if let current = steps.last { StepLabel(step: current, lines: 2) }
        }
        .accessibilityLabel("实时进度")
    }
}

struct StepLabel: View {
    let step: AgentStep
    let lines: Int

    var body: some View {
        let (icon, verb) = switch step.kind {
        case .say, .draft: ("text.bubble", "")
        case .read: ("doc.text", "读取 ")
        case .search: ("magnifyingglass", "搜索 ")
        case .edit: ("pencil", "修改 ")
        case .run: ("terminal", "运行 ")
        case .tool: ("wrench.and.screwdriver", "调用 ")
        }
        return Label { Text(verbatim: verb + step.text).lineLimit(lines).textSelection(.enabled) } icon: { Image(systemName: icon) }
            .scaledFont(.callout).foregroundStyle(Palette.fine)
    }
}
