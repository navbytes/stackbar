#if canImport(SwiftUI)
import Charts
import SwiftUI
import StackbarProtocol

struct ChartNodeView: View {
    let values: [Double]
    let kind: ChartKind
    let label: String?
    let role: Role
    let options: ChartOptions
    /// A styled foreground, which colors the marks in place of the role.
    var tint: Color? = nil

    /// The series color: the styled foreground, else the role's.
    private var main: Color { tint ?? role.color }

    struct Point: Identifiable {
        let index: Int
        let value: Double
        let name: String
        var id: Int { index }
    }

    private static let palette: [Color] = [.orange, .green, .purple, .pink, .teal, .yellow, .indigo, .gray]

    private var points: [Point] {
        values.enumerated().map { index, value in
            let names = options.labels ?? []
            return Point(index: index, value: value, name: names.indices.contains(index) ? names[index] : "\(index + 1)")
        }
    }

    private func formatted(_ value: Double) -> String {
        ChartNumber.format(value) + (options.unit ?? "")
    }

    private func color(_ index: Int) -> Color {
        index == 0 ? main : Self.palette[(index - 1) % Self.palette.count]
    }

    /// The highlighted point, or the latest one, as "Mon 3.5h".
    private var summary: String? {
        let points = points
        if let index = options.highlight, points.indices.contains(index) {
            return "\(options.labels == nil ? "" : points[index].name + " ")\(formatted(points[index].value))"
        }
        guard let last = points.last else { return nil }
        if kind == .heatmap { return "\(values.filter { $0 > 0 }.count) active days" }
        return kind == .bar ? "Total \(formatted(values.reduce(0, +)))" : "Now \(formatted(last.value))"
    }

    var body: some View {
        if options.compact == true, kind != .donut, kind != .heatmap {
            sparkline
        } else {
            full
        }
    }

    /// Marks alone, filling the frame, with the latest value dotted.
    private var sparkline: some View {
        Chart {
            ForEach(points) { point in
                if kind == .bar {
                    BarMark(x: .value("Point", String(point.index)), y: .value("Value", point.value))
                        .foregroundStyle(point.index == values.count - 1 ? main : main.opacity(0.45))
                        .cornerRadius(2)
                } else {
                    if kind == .area {
                        AreaMark(x: .value("Point", point.index), y: .value("Value", point.value))
                            .foregroundStyle(LinearGradient(colors: [main.opacity(0.4), main.opacity(0)], startPoint: .top, endPoint: .bottom))
                            .interpolationMethod(.monotone)
                    }
                    LineMark(x: .value("Point", point.index), y: .value("Value", point.value))
                        .foregroundStyle(main)
                        .lineStyle(StrokeStyle(lineWidth: 2, lineCap: .round))
                        .interpolationMethod(.monotone)
                }
            }
            if kind != .bar, let last = points.last {
                PointMark(x: .value("Point", last.index), y: .value("Value", last.value))
                    .foregroundStyle(main)
                    .symbolSize(28)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text([label, summary].compactMap { $0 }.joined(separator: ", ")))
    }

    private var full: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                if let label { Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary) }
                Spacer(minLength: 8)
                if kind != .donut, let summary {
                    Text(summary).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
            }
            switch kind {
            case .donut: donut
            case .heatmap: HeatmapView(values: values, names: options.labels ?? [], unit: options.unit ?? "", color: main)
            case .line, .bar, .area: series
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var series: some View {
        Chart {
            ForEach(points) { point in
                if kind == .bar {
                    BarMark(x: .value("Point", String(point.index)), y: .value("Value", point.value))
                        .foregroundStyle(options.highlight == nil || options.highlight == point.index ? main : main.opacity(0.4))
                        .cornerRadius(3)
                } else if kind == .area {
                    AreaMark(x: .value("Point", point.index), y: .value("Value", point.value))
                        .foregroundStyle(LinearGradient(colors: [main.opacity(0.35), main.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                        .interpolationMethod(.monotone)
                    LineMark(x: .value("Point", point.index), y: .value("Value", point.value))
                        .foregroundStyle(main)
                        .interpolationMethod(.monotone)
                } else {
                    LineMark(x: .value("Point", point.index), y: .value("Value", point.value))
                        .foregroundStyle(main)
                        .interpolationMethod(.monotone)
                }
            }
            if let goal = options.goal {
                RuleMark(y: .value("Goal", goal))
                    .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    .foregroundStyle(Color.secondary)
            }
            if kind != .bar, let index = options.highlight, values.indices.contains(index) {
                PointMark(x: .value("Point", index), y: .value("Value", values[index]))
                    .foregroundStyle(main)
                    .symbolSize(30)
            }
        }
        .chartXAxis {
            if options.labels != nil {
                AxisMarks { value in
                    AxisValueLabel {
                        Text(xName(value))
                    }
                }
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: .automatic(desiredCount: 3)) { value in
                AxisGridLine().foregroundStyle(Color.primary.opacity(0.08))
                AxisValueLabel {
                    if let number = value.as(Double.self) { Text(formatted(number)) }
                }
            }
        }
        .frame(height: options.labels == nil ? 72 : 96)
    }

    private func xName(_ value: AxisValue) -> String {
        let names = options.labels ?? []
        let index = value.as(Int.self) ?? value.as(String.self).flatMap(Int.init) ?? -1
        return names.indices.contains(index) ? names[index] : ""
    }

    private var donut: some View {
        let total = values.reduce(0, +)
        return HStack(spacing: 14) {
            Chart(points) { point in
                SectorMark(angle: .value("Value", max(point.value, 0)), innerRadius: .ratio(0.64), angularInset: 1.5)
                    .cornerRadius(3)
                    .foregroundStyle(color(point.index))
            }
            .chartLegend(.hidden)
            .frame(width: 92, height: 92)
            .overlay {
                VStack(spacing: 0) {
                    Text(formatted(total)).font(.headline.monospacedDigit())
                    Text("total").font(.caption2).foregroundStyle(.secondary)
                }
            }
            VStack(alignment: .leading, spacing: 4) {
                ForEach(points) { point in
                    HStack(spacing: 6) {
                        Circle().fill(color(point.index)).frame(width: 8, height: 8)
                        Text(point.name).font(.caption).lineLimit(1)
                        Spacer(minLength: 4)
                        Text(formatted(point.value)).font(.caption.monospacedDigit())
                        if total > 0 {
                            Text(String(format: "%.1f%%", point.value / total * 100))
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                .frame(minWidth: 40, alignment: .trailing)
                        }
                    }
                }
            }
        }
    }
}

/// Days as squares in week columns, Sunday on top, like a contribution
/// graph: five shades of the role's color by quartile of the active days.
struct HeatmapView: View {
    let values: [Double]
    let names: [String]
    let unit: String
    let color: Color

    var body: some View {
        let layout = HeatmapLayout(count: values.count, todayRow: Calendar.current.component(.weekday, from: Date()) - 1)
        let levels = HeatmapLayout.levels(values)
        let gap = 0.25
        VStack(alignment: .trailing, spacing: 6) {
            Canvas { context, size in
                let side = size.width / (Double(layout.columns) * (1 + gap) - gap)
                for index in values.indices {
                    let (column, row) = layout.cell(index)
                    let rect = CGRect(x: Double(column) * side * (1 + gap), y: Double(row) * side * (1 + gap), width: side, height: side)
                    context.fill(Path(roundedRect: rect, cornerRadius: side * 0.22), with: .color(shade(levels[index])))
                }
            }
            .aspectRatio((Double(layout.columns) * (1 + gap) - gap) / (7 * (1 + gap) - gap), contentMode: .fit)
            .frame(maxWidth: .infinity)
            .accessibilityLabel(summary)
            HStack(spacing: 3) {
                Text("Less").font(.caption2).foregroundStyle(.secondary)
                ForEach(0..<5, id: \.self) { level in
                    RoundedRectangle(cornerRadius: 2).fill(shade(level)).frame(width: 9, height: 9)
                }
                Text("More").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }

    private var summary: String {
        guard let peak = values.indices.max(by: { values[$0] < values[$1] }) else { return "No days" }
        let name = names.indices.contains(peak) ? names[peak] : "day \(peak + 1)"
        return "\(values.filter { $0 > 0 }.count) active days; busiest \(name), \(ChartNumber.format(values[peak]))\(unit)"
    }

    private func shade(_ level: Int) -> Color {
        level == 0 ? Color.primary.opacity(0.08) : color.opacity([0, 0.3, 0.5, 0.75, 1][min(level, 4)])
    }
}

/// A series drawn as a line scaled to its own min and max.
public struct Sparkline: Shape {
    let values: [Double]

    public init(values: [Double]) { self.values = values }

    public func path(in rect: CGRect) -> Path {
        var path = Path()
        guard values.count > 1, let low = values.min(), let high = values.max() else { return path }
        let span = high - low
        for (index, value) in values.enumerated() {
            let x = rect.minX + rect.width * CGFloat(index) / CGFloat(values.count - 1)
            let fraction = span == 0 ? 0.5 : (value - low) / span
            let point = CGPoint(x: x, y: rect.maxY - rect.height * CGFloat(fraction))
            if index == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }
}
#endif
