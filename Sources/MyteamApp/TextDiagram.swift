import SwiftUI

/// Keep a closed text frame in one selectable code block. The fallback font for
/// Chinese is not exactly two Latin cells wide, even with a monospaced font.
struct TextDiagram {
    let display: AttributedString

    private struct Cell {
        let text: Substring
        let rule: Bool
        let width: CGFloat
    }

    init?(_ source: String, language: String) {
        guard ["", "text", "txt", "plaintext", "plain", "ascii", "diagram"].contains(language.lowercased()),
              source.utf8.count <= 32_768, source.hasPrefix("┌"), !source.contains("\t") else { return nil }
        let body = source.hasSuffix("\n") ? source.dropLast() : source[...]
        let lines = body.split(separator: "\n", omittingEmptySubsequences: false)
        guard (3...128).contains(lines.count) else { return nil }
        let font = NSFont.monospacedSystemFont(ofSize: ReplyDocument.Code.fontSize, weight: .regular)
        func width(_ text: Substring) -> CGFloat {
            (String(text) as NSString).size(withAttributes: [.font: font]).width
        }
        let unit = width(" ")
        var rows: [(joints: [Character], cells: [Cell])] = []
        var widths = [CGFloat]()
        var fullWidth: CGFloat = 0
        var verticals = 0
        for (index, row) in lines.enumerated() {
            let top = index == 0, bottom = index == lines.count - 1
            guard let first = row.first, let last = row.last,
                  top ? first == "┌" && last == "┐" :
                  bottom ? first == "└" && last == "┘" :
                  "│├".contains(first) && "│┤".contains(last) else { return nil }

            let joints = Array(row.filter { "┌┐└┘│├┤┬┴┼".contains($0) })
            guard joints.dropFirst().dropLast().allSatisfy({ "│├┤┬┴┼".contains($0) }),
                  joints.filter({ "│├┤└┘┴┼".contains($0) }).count == verticals else { return nil }
            verticals = joints.filter { "│├┤┌┐┬┼".contains($0) }.count
            let parts = row.dropFirst().dropLast().split(omittingEmptySubsequences: false) {
                "│├┤┬┴┼".contains($0)
            }
            guard parts.count <= 12 else { return nil }
            if parts.count > 1 {
                if widths.isEmpty { widths = Array(repeating: 0, count: parts.count) }
                guard widths.count == parts.count else { return nil }
            }
            var cells = [Cell]()
            for (j, part) in parts.enumerated() {
                let rule = part.allSatisfy { $0 == "─" }
                guard !part.isEmpty, rule == "┌└├┬┴┼".contains(joints[j]),
                      rule == "┐┘┤┬┴┼".contains(joints[j+1]) else { return nil }
                let size = width(part)
                let padded = !rule && part.first == " " && part.last != " " ? size + unit : size
                if parts.count == 1 { fullWidth = max(fullWidth, padded) }
                else { widths[j] = max(widths[j], padded) }
                cells.append(Cell(text: part, rule: rule, width: size))
            }
            rows.append((joints, cells))
        }
        guard verticals == 0 else { return nil }
        if !widths.isEmpty {
            let combined = widths.reduce(0, +) + CGFloat(widths.count - 1) * unit
            widths[widths.count - 1] += max(0, fullWidth - combined)
            fullWidth = max(fullWidth, combined)
        }

        // Adjust only the advance before a joint, spreading it across horizontal
        // strokes so they still touch. Unsupported layouts stay verbatim.
        var output = AttributedString()
        for (i, row) in rows.enumerated() {
            if i > 0 { output.append(AttributedString("\n")) }
            output.append(AttributedString(String(row.joints[0])))
            for (j, cell) in row.cells.enumerated() {
                let target = row.cells.count == 1 ? fullWidth : widths[j]
                let extra = target - cell.width
                var value = AttributedString(String(cell.text))
                if cell.rule {
                    let spacing = extra / CGFloat(cell.text.count)
                    guard spacing <= unit * 0.2 else { return nil }
                    value.kern = spacing
                } else if extra > 0 {
                    let last = value.characters.index(before: value.endIndex)
                    value[last...].kern = extra
                }
                output.append(value)
                output.append(AttributedString(String(row.joints[j+1])))
            }
        }
        display = output
    }
}
