import PulseCore
import SwiftUI

extension LocalDay {
    var chartDate: Date { start(in: .current) }
    var shortDate: String { chartDate.formatted(.dateTime.day().month(.abbreviated)) }
}

extension DayRange {
    var shortTitle: String { "\(first.shortDate) – \(last.shortDate)" }
}

/// A heading that opens the matching detail screen.
struct TrendHeader: View {
    let title: String
    var route: Route?

    var body: some View {
        if let route {
            NavigationLink(value: route) {
                HStack(spacing: Space.xs) {
                    label
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens details")
        } else {
            label.frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
    }

    private var label: some View {
        Text(title).font(.title3.weight(.semibold)).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
    }
}

/// A full-width row that leads somewhere.
struct TrendLinkRow: View {
    let title: String
    let detail: String
    let route: Route

    var body: some View {
        NavigationLink(value: route) {
            HStack(spacing: Space.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary)
                    Text(detail).font(.footnote).foregroundStyle(Palette.textSecondary)
                }
                .multilineTextAlignment(.leading)
                Spacer(minLength: Space.s)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                    .accessibilityHidden(true)
            }
            .padding(.vertical, Space.m)
            .frame(minHeight: 56)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// One metric over the range, with its average and how it compares with the period before.
struct MetricTrendSection: View {
    let metric: MetricID
    let data: TrendsData
    var title: String?
    @Environment(\.metricFormatter) private var formatter

    var body: some View {
        let values = data.values[metric] ?? [:]
        let points = TrendsMath.points(values, in: data.range, weekly: data.choice.isWeekly)
        let comparison = TrendsMath.compare(values, current: data.range, previous: data.range.preceding)
        VStack(alignment: .leading, spacing: Space.s) {
            TrendHeader(title: title ?? metric.title, route: .metric(metric))
            if points.count < 2 {
                Text(values.keys.contains(where: data.range.contains)
                     ? "More days are needed to draw a trend." : "Nothing recorded in the last \(data.choice.title).")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary)
            } else {
                chart(points, comparison)
            }
        }
    }

    private func chart(_ points: [TrendPoint], _ comparison: PeriodComparison) -> some View {
        let segments = TrendsMath.segments(points, step: data.choice.isWeekly ? 7 : 1)
        return InteractiveTimeSeriesChart(
            points: zip(points, segments).map { ChartPoint(date: $0.day.chartDate, value: $0.value, segment: $1) },
            color: metric.color,
            domain: min(points[0].day, data.range.first).chartDate...data.range.last.chartDate,
            height: 132,
            format: { formatter.format($0, for: metric).joined },
            dateFormat: .dateTime.day().month(.abbreviated),
            caption: TrendText.caption(comparison, metric: metric, range: data.choice, formatter: formatter),
            summaryValue: comparison.mean.map { formatter.format($0, for: metric).joined } ?? "–")
    }
}

enum TrendText {
    static func caption(_ comparison: PeriodComparison, metric: MetricID, range: TrendRange, formatter: MetricFormatter) -> String {
        let base = "Average of \(comparison.count) \(comparison.count == 1 ? "day" : "days")"
        guard let change = comparison.change else { return "\(base). Too little earlier data to compare." }
        return "\(base). \(delta(change, metric: metric, formatter: formatter)) the \(range.title) before."
    }

    /// "Up 3 ms on", "Down 12m on", "Same as".
    static func delta(_ change: Double, metric: MetricID, formatter: MetricFormatter) -> String {
        let magnitude = self.magnitude(change, metric: metric, formatter: formatter)
        guard let magnitude else { return "Same as" }
        return "\(change > 0 ? "Up" : "Down") \(magnitude) on"
    }

    /// `nil` when the difference rounds to nothing.
    static func magnitude(_ change: Double, metric: MetricID, formatter: MetricFormatter) -> String? {
        let size = abs(change)
        // Temperature differences convert without the offset.
        if metric == .wristTemperature {
            let value = formatter.units == .metric ? size : size * 9 / 5
            return value < 0.05 ? nil : formatter.number(value, 1) + (formatter.units == .metric ? " °C" : " °F")
        }
        let text = formatter.format(size, for: metric)
        return text.value == formatter.format(0, for: metric).value ? nil : text.joined
    }
}
