import Charts
import PulseCore
import SwiftUI

nonisolated struct ChartPoint: Identifiable, Hashable {
    var date: Date
    var value: Double
    /// Spread within the bucket, drawn as a soft band when present.
    var low: Double?
    var high: Double?
    /// Points in different segments are not joined: a gap in the data is a gap in the line.
    var segment = 0

    var id: Date { date }

    /// Splits into segments wherever consecutive points are further apart than `maximumGap`.
    static func segmented(_ points: [ChartPoint], maximumGap: TimeInterval) -> [ChartPoint] {
        var result = points
        var segment = 0
        for index in result.indices {
            if index > 0, result[index].date.timeIntervalSince(result[index - 1].date) > maximumGap { segment += 1 }
            result[index].segment = segment
        }
        return result
    }
}

/// Line or bar chart with scrubbing. While the finger is down the header shows the inspected point.
struct InteractiveTimeSeriesChart: View {
    enum Style { case line, bars }

    let points: [ChartPoint]
    var color: Color = Palette.heart
    var style: Style = .line
    var baseline: ClosedRange<Double>?
    var domain: ClosedRange<Date>?
    var zeroBased = false
    /// Fixed scale for values that have one, such as a level from 0 to 100.
    var bounds: ClosedRange<Double>?
    var unit: Calendar.Component = .day
    var height: CGFloat = 220
    let format: (Double) -> String
    var dateFormat: Date.FormatStyle = .dateTime.weekday(.abbreviated).day().month(.abbreviated)
    /// Shown in the header when nothing is selected.
    var caption: String = ""
    /// Leave empty when the same number already stands above the chart.
    var summaryValue: String = ""

    @State private var selection: Date?

    private var selected: ChartPoint? {
        guard let selection else { return nil }
        return points.min { abs($0.date.timeIntervalSince(selection)) < abs($1.date.timeIntervalSince(selection)) }
    }

    private var valueDomain: ClosedRange<Double> {
        if let bounds { return bounds }
        let lows = points.map { $0.low ?? $0.value } + (baseline.map { [$0.lowerBound] } ?? [])
        let highs = points.map { $0.high ?? $0.value } + (baseline.map { [$0.upperBound] } ?? [])
        guard let low = lows.min(), let high = highs.max() else { return 0...1 }
        let pad = max((high - low) * 0.12, abs(high) * 0.02, 0.5)
        return (zeroBased || style == .bars ? min(0, low) : low - pad)...(high + pad)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                if summaryValue.isEmpty {
                    Text(selected.map { "\(format($0.value)) at \($0.date.formatted(dateFormat))" } ?? caption)
                        .font(.subheadline.weight(.medium)).foregroundStyle(selected == nil ? Palette.textSecondary : Palette.textPrimary)
                } else {
                    Text(selected.map { format($0.value) } ?? summaryValue)
                        .font(.metric(.title2)).foregroundStyle(Palette.textPrimary)
                    Text(selected.map { $0.date.formatted(dateFormat) } ?? caption)
                        .font(.footnote).foregroundStyle(Palette.textSecondary)
                }
            }
            .accessibilityElement(children: .combine)
            chart.frame(height: height)
        }
        .sensoryFeedback(.selection, trigger: selected?.id) { _, new in new != nil }
    }

    private var chart: some View {
        Chart {
            if let baseline {
                RectangleMark(yStart: .value("Normal low", baseline.lowerBound), yEnd: .value("Normal high", baseline.upperBound))
                    .foregroundStyle(color.opacity(0.12))
                    .accessibilityLabel("Your normal range")
            }
            ForEach(points) { point in
                switch style {
                case .line:
                    if let low = point.low, let high = point.high {
                        AreaMark(x: .value("Time", point.date), yStart: .value("Low", low), yEnd: .value("High", high),
                                 series: .value("Range", "r\(point.segment)"))
                            .foregroundStyle(color.opacity(0.16))
                            .interpolationMethod(.monotone)
                    }
                    LineMark(x: .value("Time", point.date), y: .value("Value", point.value),
                             series: .value("Segment", "s\(point.segment)"))
                        .foregroundStyle(color)
                        .lineStyle(.init(lineWidth: 2, lineCap: .round, lineJoin: .round))
                        .interpolationMethod(.monotone)
                    if points.count <= 45 {
                        PointMark(x: .value("Time", point.date), y: .value("Value", point.value))
                            .symbolSize(points.count <= 14 ? 28 : 12).foregroundStyle(color)
                    }
                case .bars:
                    BarMark(x: .value("Time", point.date, unit: unit), y: .value("Value", point.value), width: .ratio(0.62))
                        .foregroundStyle(selected == nil || selected == point ? color : color.opacity(0.35))
                        .cornerRadius(3)
                }
            }
            if let selected {
                RuleMark(x: .value("Selected", selected.date, unit: style == .bars ? unit : .second))
                    .foregroundStyle(Palette.textSecondary.opacity(style == .bars ? 0 : 0.6))
                    .lineStyle(.init(lineWidth: 1))
                if style == .line {
                    PointMark(x: .value("Time", selected.date), y: .value("Value", selected.value))
                        .symbolSize(90).foregroundStyle(color)
                }
            }
        }
        .chartXSelection(value: $selection)
        .chartYScale(domain: valueDomain)
        .chartXScale(domain: domain ?? defaultDomain)
        .chartYAxis {
            AxisMarks(position: .trailing, values: .automatic(desiredCount: 4)) { value in
                AxisGridLine().foregroundStyle(Palette.hairline)
                AxisValueLabel {
                    if let number = value.as(Double.self) { Text(format(number)).font(.caption2).foregroundStyle(Palette.textSecondary) }
                }
            }
        }
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: isWithinHours ? 3 : 5)) { _ in
                // A night touches two dates; repeating them under every hour would not fit.
                if isWithinHours {
                    AxisValueLabel(format: .dateTime.hour().minute()).font(.caption2).foregroundStyle(Palette.textSecondary)
                } else if isWithinADay {
                    AxisValueLabel(format: .dateTime.hour()).font(.caption2).foregroundStyle(Palette.textSecondary)
                } else {
                    AxisValueLabel().font(.caption2).foregroundStyle(Palette.textSecondary)
                }
            }
        }
    }

    private var shownHours: Double {
        let shown = domain ?? defaultDomain
        return shown.upperBound.timeIntervalSince(shown.lowerBound) / 3600
    }
    private var isWithinADay: Bool { shownHours <= 36 }
    /// Short enough that several marks share an hour, like a workout.
    private var isWithinHours: Bool { shownHours <= 4 }

    private var defaultDomain: ClosedRange<Date> {
        guard let first = points.first?.date, let last = points.last?.date, first < last else {
            let anchor = points.first?.date ?? .now
            return anchor.addingTimeInterval(-43_200)...anchor.addingTimeInterval(43_200)
        }
        return first...(style == .bars ? last.addingTimeInterval(unit == .hour ? 3600 : 86_400) : last)
    }
}

/// A word-sized trend. Decorative next to a labelled value, so hidden from VoiceOver.
struct TrendSparkline: View {
    /// `nil` marks a day without data and breaks the line.
    let values: [Double?]
    var color: Color = Palette.recovery
    var band: ClosedRange<Double>?

    var body: some View {
        Canvas { context, size in
            let known = values.compactMap { $0 }
            guard let rawLow = known.min(), let rawHigh = known.max(), values.count > 1 else { return }
            let low = min(rawLow, band?.lowerBound ?? rawLow), high = max(rawHigh, band?.upperBound ?? rawHigh)
            let span = max(high - low, 0.0001), inset: CGFloat = 3
            func y(_ value: Double) -> CGFloat { inset + (1 - (value - low) / span) * (size.height - inset * 2) }
            func x(_ index: Int) -> CGFloat { inset + CGFloat(index) / CGFloat(values.count - 1) * (size.width - inset * 2) }
            if let band {
                let rect = CGRect(x: 0, y: y(band.upperBound), width: size.width, height: max(2, y(band.lowerBound) - y(band.upperBound)))
                context.fill(Path(roundedRect: rect, cornerRadius: 2), with: .color(color.opacity(0.14)))
            }
            var path = Path()
            var pen = false
            for (index, value) in values.enumerated() {
                guard let value else { pen = false; continue }
                let point = CGPoint(x: x(index), y: y(value))
                if pen { path.addLine(to: point) } else { path.move(to: point) }
                pen = true
            }
            context.stroke(path, with: .color(color), style: .init(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
            if let index = values.lastIndex(where: { $0 != nil }), let value = values[index] {
                context.fill(Path(ellipseIn: CGRect(x: x(index) - 2.5, y: y(value) - 2.5, width: 5, height: 5)), with: .color(color))
            }
        }
        .accessibilityHidden(true)
    }
}

#Preview("Charts") {
    ScrollView {
        VStack(spacing: 32) {
            InteractiveTimeSeriesChart(points: PreviewData.trend, color: Palette.recovery, baseline: 42...55,
                                       format: { "\(Int($0)) ms" }, caption: "30-day average", summaryValue: "49 ms")
            InteractiveTimeSeriesChart(points: PreviewData.trend, color: Palette.strain, style: .bars,
                                       format: { "\(Int($0))" }, caption: "Daily strain", summaryValue: "47")
            TrendSparkline(values: PreviewData.trend.map(\.value), band: 42...55).frame(width: 120, height: 36)
        }.padding()
    }.screenBackground()
}
