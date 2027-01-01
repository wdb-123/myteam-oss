import Foundation

/// Stable identifiers are also used by the phone protocol and the bundled skills.
public enum PaperStudy: String, CaseIterable, Sendable {
    case triage, guide, reproduce
    /// A whole-paper Chinese 解读, saved as the paper's reading. Started from the phone.
    case reading

    /// What the Mac's reader offers. 解读 is written into the library instead of a discussion.
    public static let reader: [PaperStudy] = [.triage, .guide, .reproduce]

    public var title: String {
        switch self {
        case .triage: "速读"
        case .guide: "AI 带读"
        case .reproduce: "逆向复现"
        case .reading: "解读"
        }
    }

    public var question: String {
        switch self {
        case .triage: "这篇论文做了什么，值得继续读吗？"
        case .guide: "从基础讲清本页的关键思路，举一个例子。"
        case .reproduce: "如何从一条样本开始，复现最重要的实验结果？"
        case .reading: "通读全文，写一份中文解读。"
        }
    }

    public func evidence(_ pages: [(number: Int, text: String)], total: Int) -> String {
        let limit = self == .guide ? 9000 : (self == .triage ? 26000 : (self == .reading ? 40000 : 54000))
        let readable = pages.filter { !$0.text.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
        guard !readable.isEmpty else { return "无可提取的原文。仅依据可见截图或资料，注明未核实项。" }
        // Keep some text from every page, then allocate slack to complete results tables first.
        let base = limit / readable.count / 2
        let lengths = readable.map { $0.text.count }
        var sizes = lengths.map { min(base,$0) }
        var remaining = limit - sizes.reduce(0,+)
        let tables = readable.indices.filter { i in
            readable[i].text.range(of:#"(?im)^\s*(?:table|表)\s*\d+\s*[:.：]"#,options:.regularExpression) != nil
        }
        for i in tables where remaining > 0 {
            let extra = min(remaining, min(6000,lengths[i]) - sizes[i])
            sizes[i] += max(0,extra)
            remaining -= max(0,extra)
        }
        var unsatisfied = readable.indices.filter { sizes[$0] < lengths[$0] }
        while remaining > 0 && !unsatisfied.isEmpty {
            let share = max(1, remaining / unsatisfied.count)
            for i in unsatisfied where remaining > 0 {
                let extra = min(share, remaining, lengths[i] - sizes[i])
                sizes[i] += extra
                remaining -= extra
            }
            unsatisfied.removeAll { sizes[$0] == lengths[$0] }
        }
        return "原文共 \(total) 页，以下为分页节选，可能有跨栏、公式或图表缺失。\n" + zip(readable,sizes).map { page,size in
            let text = page.text
            let excerpt = text.count <= size ? text : String(text.prefix(size * 2 / 3)) + "\n[…]\n" + text.suffix(size / 3)
            return "[PDF 第 \(page.number) 页]\n\(excerpt)"
        }.joined(separator:"\n\n")
    }
}
