import SwiftUI

/// A paper task written by the phone or the reader, not by the owner's hand. The chat shows what
/// was asked about which paper; the generated instructions stay one click away.
struct PaperRequest: Equatable {
    let kind: String
    let title: String
    let page: Int?
    let question: String?

    private static let modes = "速读|逆向复现|AI 带读|带读|解读"
    nonisolated(unsafe) private static let phoneStudy = try! Regex("^【(\(modes))】《(.+)》$")
    nonisolated(unsafe) private static let readerStudy = try! Regex("^《(.+)》【(\(modes))】(.*)$")
    nonisolated(unsafe) private static let phoneGuide = try! Regex("^带读论文《(.+)》第 ?(\\d+) ?页。?$")
    nonisolated(unsafe) private static let phoneReading = try! Regex("^(重新)?解读论文《(.+)》[：:].*$")

    static func parse(_ text: String) -> PaperRequest? {
        guard text.count < 60_000, text.contains("《") else { return nil }
        let parts = text.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false)
        let head = String(parts.first ?? "").trimmingCharacters(in: .whitespaces)
        let rest = parts.count > 1 ? String(parts[1]) : ""
        func group(_ match: Regex<AnyRegexOutput>.Match, _ i: Int) -> String? {
            match.output[i].substring.map(String.init)
        }
        func firstLine(_ s: String) -> String? {
            let line = s.split(separator: "\n").first.map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            return line.isEmpty ? nil : String(line.prefix(200))
        }
        if let m = try? phoneStudy.wholeMatch(in: head), let kind = group(m, 1), let title = group(m, 2) {
            return PaperRequest(kind: kind, title: title, page: nil, question: firstLine(rest))
        }
        if let m = try? readerStudy.wholeMatch(in: head), let title = group(m, 1), let kind = group(m, 2) {
            return PaperRequest(kind: kind, title: title, page: nil, question: group(m, 3).flatMap(firstLine))
        }
        if let m = try? phoneGuide.wholeMatch(in: head), let title = group(m, 1) {
            return PaperRequest(kind: "AI 带读", title: title, page: group(m, 2).flatMap { Int($0) }, question: firstLine(rest))
        }
        if let m = try? phoneReading.wholeMatch(in: head), let title = group(m, 2) {
            return PaperRequest(kind: group(m, 1) == nil ? "解读" : "重新解读", title: title, page: nil, question: nil)
        }
        return nil
    }
}

struct PaperRequestCard: View {
    let request: PaperRequest
    let text: String
    var sentAt: Date?
    var open: ((String) -> Void)?
    @State private var full = false
    @State private var hovering = false

    var body: some View {
        OutgoingColumn {
            VStack(alignment: .trailing, spacing: 4) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "doc.text.magnifyingglass")
                        Text(request.kind).fontWeight(.semibold)
                        if let page = request.page { Text("· 第 \(page) 页") }
                    }.scaledFont(.callout).foregroundStyle(Palette.fine)
                    Text(verbatim: request.title).scaledFont(.system(size: 14, weight: .medium))
                        .lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if let question = request.question {
                        Text(verbatim: question).scaledFont(.callout).foregroundStyle(Palette.fine)
                            .lineLimit(full ? nil : 2).fixedSize(horizontal: false, vertical: true)
                    }
                    if full {
                        Text(verbatim: text).scaledFont(.caption).foregroundStyle(Palette.fine)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                    HStack(spacing: 14) {
                        if let open { Button("在文献中打开") { open(request.title) } }
                        Button(full ? "收起指令" : "查看完整指令") { full.toggle() }
                    }.buttonStyle(.link).scaledFont(.caption).foregroundStyle(Palette.blue)
                }
                .padding(.horizontal, 14).padding(.vertical, 11)
                .frame(maxWidth: 440, alignment: .leading)
                .background(Palette.tan.opacity(0.35), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.tan, lineWidth: 1))
                .accessibilityElement(children: .combine)
                .accessibilityLabel(Text("论文请求，\(request.kind)，\(request.title)"))
                if let sentAt {
                    Text(sentAt.formatted(date: Calendar.current.isDateInToday(sentAt) ? .omitted : .abbreviated, time: .shortened))
                        .scaledFont(.caption).foregroundStyle(Palette.fine).opacity(hovering ? 1 : 0).padding(.trailing, 4)
                }
            }
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
        }.padding(.top, 4)
    }
}

/// 今天 / 昨天 / 12月28日 周一, centred between hairlines.
struct DayDivider: View {
    let title: String
    var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(Palette.tan).frame(height: 1)
            Text(title).scaledFont(.caption).foregroundStyle(Palette.fine).fixedSize()
            Rectangle().fill(Palette.tan).frame(height: 1)
        }.padding(.vertical, 6).accessibilityAddTraits(.isHeader)
    }
}
