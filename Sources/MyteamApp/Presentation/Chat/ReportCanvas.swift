import Charts
import SwiftUI
import MyteamCore

/// The source blocks are the only document. An optional plot belongs to its table.
struct ReportCanvas: View {
    let source: String
    let directory: String?
    let title: String

    init(_ source: String, directory: String?, title: String) {
        self.source = source
        self.directory = directory
        self.title = title
    }

    var body: some View {
        MarkdownReply(source, directory: directory, report: true).equatable()
            .accessibilityLabel(Text(verbatim: title))
            .accessibilityIdentifier("report-document")
    }
}

extension ReplyDocument {
    static func charts(in blocks: [Block]) -> [Int:[ReportSeries]] {
        var result = [Int:[ReportSeries]]()
        var unit: String?
        for (index, block) in blocks.enumerated() {
            switch block.content {
            case .text(let text, let level):
                let found = ReportSeries.statedUnit(String(text.characters.prefix(256)))
                if level > 0 || found != nil { unit = found }
            case .table(let columns, let rows):
                defer { unit = nil }
                guard rows.count <= 500, columns.count <= 80 else { continue }
                let cells = rows.map { $0.map { String($0.characters).trimmingCharacters(in:.whitespacesAndNewlines) } }
                let series = ReportSeries.extract(cells, unit: ReportSeries.statedUnit(cells.first?.first ?? "") ?? unit)
                if !series.isEmpty { result[index] = series }
            case .rule: unit = nil
            default: break
            }
        }
        return result
    }
}

struct ReportPlot: View {
    let series: [ReportSeries]
    @State private var selected = 0
    private let accent = Color(red: 0.02, green: 0.40, blue: 0.38)

    var body: some View {
        if let item = series.indices.contains(selected) ? series[selected] : series.first {
            VStack(alignment:.leading, spacing:12) {
                HStack(alignment:.firstTextBaseline, spacing:8) {
                    if series.count > 1 {
                        Menu {
                            Picker("图表指标", selection:$selected) {
                                ForEach(series.indices, id:\.self) { i in
                                    Text(verbatim:series[i].name).tag(i)
                                }
                            }.pickerStyle(.inline)
                        } label: {
                            Text(verbatim:item.name).lineLimit(1)
                        }.menuStyle(.borderlessButton).fixedSize(horizontal:false,vertical:true)
                            .accessibilityLabel("切换图表指标，当前" + item.name)
                    } else {
                        Text(verbatim:item.name).fontWeight(.medium)
                    }
                    if !item.unit.isEmpty && !item.name.contains(item.unit) {
                        Text(verbatim:item.unit).foregroundStyle(Palette.fine)
                    }
                    Spacer(minLength:0)
                    if let change = item.change {
                        Text(verbatim:"较上期 " + change).monospacedDigit().foregroundStyle(Palette.fine)
                            .fixedSize(horizontal:false, vertical:true)
                    }
                }.scaledFont(.callout)
                Chart(item.points, id:\.label) { point in
                    if item.isTrend {
                        LineMark(x:.value("期间",point.label), y:.value(item.name,point.value))
                            .lineStyle(StrokeStyle(lineWidth:2,lineJoin:.round))
                        if item.points.count <= 12 {
                            PointMark(x:.value("期间",point.label), y:.value(item.name,point.value)).symbolSize(26)
                        }
                    } else {
                        BarMark(x:.value("项目",point.label), y:.value(item.name,point.value),
                                width:.ratio(item.points.count < 6 ? 0.38 : 0.68))
                            .cornerRadius(3)
                    }
                }
                .chartXAxis { AxisMarks { AxisValueLabel(collisionResolution:.greedy) } }
                .chartYAxis { AxisMarks(position:.leading) { AxisGridLine(); AxisValueLabel() } }
                .chartYScale(range:.plotDimension(startPadding:4,endPadding:8))
                .foregroundStyle(accent).frame(height:154)
            }
            .padding(.horizontal,14).padding(.vertical,12)
            .background(Palette.ink.opacity(0.028),in:RoundedRectangle(cornerRadius:10))
            .accessibilityIdentifier("report-plot")
        }
    }
}
