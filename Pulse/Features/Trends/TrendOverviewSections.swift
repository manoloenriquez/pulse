import PulseCore
import SwiftUI

/// Calendar heatmap with a choice of metric. A day opens that metric's detail.
struct TrendCalendarSection: View {
    let data: TrendsData
    @Environment(Router.self) private var router
    @Environment(\.metricFormatter) private var formatter
    @State private var choice = MetricID.recovery

    /// Always the last seventeen weeks: enough to show a pattern while the cells stay readable.
    private var range: DayRange { DayRange(endingAt: data.range.last, count: 119) }

    private var options: [MetricID] {
        [.recovery, .sleep, .strain, data.hrv, .restingHeartRate, .sleepDuration, .steps].filter { data.values[$0] != nil }
    }

    var body: some View {
        if let metric = options.contains(choice) ? choice : options.first {
            let values = (data.values[metric] ?? [:]).filter { range.contains($0.key) }
            VStack(alignment: .leading, spacing: Space.s) {
                ViewThatFits(in: .horizontal) {
                    HStack { TrendHeader(title: "Calendar"); picker(metric) }
                    VStack(alignment: .leading) { TrendHeader(title: "Calendar"); picker(metric) }
                }
                Text("Last 17 weeks").font(.subheadline).foregroundStyle(Palette.textSecondary)
                CalendarHeatmap(range: range, values: values, color: metric.color, domain: domain(metric, values), name: metric.title) {
                    router.push(.metric(metric, day: $0))
                }
                .accessibilityAction(named: "Open latest day") {
                    if let day = values.keys.max() { router.push(.metric(metric, day: day)) }
                }
                legend(metric, values)
            }
        }
    }

    private func picker(_ metric: MetricID) -> some View {
        Picker("Calendar metric", selection: Binding(get: { metric }, set: { choice = $0 })) {
            ForEach(options) { Text($0.title).tag($0) }
        }
        .pickerStyle(.menu)
        .tint(Palette.textPrimary)
        .fixedSize()
    }

    private func domain(_ metric: MetricID, _ values: [LocalDay: Double]) -> ClosedRange<Double> {
        switch metric {
        case .recovery, .sleep, .strain: return 0...100
        default:
            guard let low = values.values.min(), let high = values.values.max(), high > low else { return 0...max(values.values.max() ?? 1, 1) }
            return low...high
        }
    }

    private func legend(_ metric: MetricID, _ values: [LocalDay: Double]) -> some View {
        let scale = domain(metric, values)
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.s) { swatches(metric, scale); Spacer(); note }
            VStack(alignment: .leading, spacing: Space.xs) { HStack(spacing: Space.s) { swatches(metric, scale) }; note }
        }
        .font(.caption)
        .foregroundStyle(Palette.textSecondary)
    }

    @ViewBuilder private func swatches(_ metric: MetricID, _ scale: ClosedRange<Double>) -> some View {
        Text(formatter.format(scale.lowerBound, for: metric).joined)
        HStack(spacing: 3) {
            ForEach(0..<4) { step in
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(metric.color.opacity(0.18 + 0.82 * Double(step) / 3))
                    .frame(width: 12, height: 12)
            }
        }
        .accessibilityHidden(true)
        Text(formatter.format(scale.upperBound, for: metric).joined)
    }

    private var note: some View { Text("Outlined days have no data") }
}

/// This period against the one before it, only where both have enough days.
struct PeriodComparisonSection: View {
    let data: TrendsData
    @Environment(\.metricFormatter) private var formatter
    @Environment(\.dynamicTypeSize) private var typeSize

    private struct Row: Identifiable {
        let metric: MetricID
        let comparison: PeriodComparison
        var id: MetricID { metric }
    }

    private var rows: [Row] {
        [.recovery, .sleepDuration, data.hrv, .restingHeartRate, .strain, .steps].compactMap { metric in
            let comparison = TrendsMath.compare(data.values[metric] ?? [:], current: data.range, previous: data.range.preceding)
            return comparison.change == nil ? nil : Row(metric: metric, comparison: comparison)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader("Compared with before", subtitle: "Last \(data.choice.title) and the \(data.choice.title) before")
            if rows.isEmpty {
                Text("A comparison needs data on at least half the days of both periods.")
                    .font(.subheadline).foregroundStyle(Palette.textSecondary)
            } else {
                VStack(spacing: 0) {
                    ForEach(rows) { row in
                        if row.metric != rows.first?.metric { Divider().overlay(Palette.hairline) }
                        line(row)
                    }
                }
                .padding(.horizontal, Space.l)
                .background(Palette.surface, in: .rect(cornerRadius: Radius.card, style: .continuous))
            }
        }
    }

    private func line(_ row: Row) -> some View {
        let now = formatter.format(row.comparison.mean ?? 0, for: row.metric)
        let before = formatter.format(row.comparison.previousMean ?? 0, for: row.metric)
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs)) : AnyLayout(HStackLayout(spacing: Space.m))
        return layout {
            VStack(alignment: .leading, spacing: 2) {
                Text(row.metric.title).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                Text("Before: \(before.joined)").font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: Space.s) }
            VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                MetricText(value: now.value, unit: now.unit, style: .title3)
                Text(change(row)).font(.footnote).foregroundStyle(Palette.textSecondary)
            }
        }
        .padding(.vertical, Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    private func change(_ row: Row) -> String {
        guard let change = row.comparison.change,
              let size = TrendText.magnitude(change, metric: row.metric, formatter: formatter) else { return "No change" }
        return "\(change > 0 ? "Up" : "Down") \(size)"
    }
}

/// How much was recorded, so that gaps are visible next to the trends they affect.
struct CoverageSection: View {
    let data: TrendsData

    private var metrics: [(String, MetricID)] {
        [("Sleep", .sleepDuration), ("Recovery", .recovery), ("Heart rate", .heartRate), ("Steps", .steps)]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeader("Data coverage", subtitle: "Days with data in the last \(data.choice.title)")
            ForEach(metrics, id: \.0) { name, metric in
                row(name, (data.values[metric] ?? [:]).keys.filter(data.range.contains).count)
            }
            if data.choice.isWeekly {
                WeeklyBars(points: weekly, color: Palette.textSecondary, summary: "Heart rate by week",
                           caption: "Days recorded each week") { "\(Int($0.rounded()))" }
            }
        }
    }

    private var weekly: [TrendPoint] {
        TrendsMath.countsPerWeek(Array((data.values[.heartRate] ?? [:]).keys), in: data.range)
    }

    private func row(_ name: String, _ count: Int) -> some View {
        VStack(spacing: Space.xs) {
            HStack {
                Text(name).foregroundStyle(Palette.textPrimary)
                Spacer()
                Text("\(count) of \(data.range.count)").monospacedDigit().foregroundStyle(Palette.textSecondary)
            }
            .font(.subheadline)
            GeometryReader { proxy in
                Capsule().fill(Palette.track)
                    .overlay(alignment: .leading) {
                        Capsule().fill(Palette.textSecondary).frame(width: proxy.size.width * Double(count) / Double(data.range.count))
                    }
            }
            .frame(height: 6)
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .combine)
    }
}
