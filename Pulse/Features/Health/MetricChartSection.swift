import PulseCore
import SwiftUI

/// Range picker, chart, average and comparison with the period before. Shared by every metric screen.
struct MetricChartSection: View {
    let metric: MetricID
    let day: LocalDay
    var baseline: Baseline?

    @Environment(HistoryStore.self) private var history
    @Environment(\.metricFormatter) private var formatter
    @State private var range: ChartRange = .month
    @State private var source: SourceID?
    @State private var series: MetricSeries?
    @State private var failed = false
    @State private var showsCustomRange = false

    private struct Request: Hashable {
        var metric: MetricID, day: LocalDay, range: ChartRange, source: SourceID?, revision: Int
    }

    private var ranges: [ChartRange] { ChartRange.standard.filter { $0 != .day || metric.hasIntraday } }
    private var days: DayRange { range.days(endingAt: day) }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            HStack(spacing: Space.s) {
                Picker("Range", selection: $range) {
                    ForEach(ranges, id: \.self) { Text($0.label).accessibilityLabel($0.spokenLabel).tag($0) }
                    if case .custom = range { Text("Custom").tag(range) }
                }
                .pickerStyle(.segmented)
                Button { showsCustomRange = true } label: {
                    Image(systemName: "calendar").font(.body.weight(.medium)).frame(width: 44, height: 44).contentShape(.rect)
                }
                .accessibilityLabel("Choose a custom range")
            }
            content
            if let series { footer(series) }
        }
        .task(id: Request(metric: metric, day: day, range: range, source: source, revision: history.revision)) { await load() }
        .sheet(isPresented: $showsCustomRange) {
            CustomRangeSheet(range: days, limit: (history.firstDay ?? day - 365)...history.today) { range = .custom($0) }
        }
        .onAppear { if metric.hasIntraday { range = .day } }
        .accessibilityIdentifier("metric.chart")
    }

    @ViewBuilder private var content: some View {
        if failed {
            ErrorState(title: "Could not load the chart", message: "Your data is safe.") { Task { await load() } }
        } else if let series, series.points.isEmpty {
            EmptyState(symbol: metric.symbol, title: "Nothing recorded",
                       message: "There is no \(metric.title.lowercased()) for \(days.count == 1 ? "this day" : "this period").")
        } else {
            let points = series?.points ?? []
            InteractiveTimeSeriesChart(
                points: points, color: metric.color, style: usesBars ? .bars : .line, baseline: baselineBand,
                domain: domain, zeroBased: isScore && series?.resolution == .intraday,
                bounds: metric == .energy && series?.resolution == .intraday ? 0...100 : nil, unit: chartUnit,
                format: { formatter.format($0, for: metric).joined }, dateFormat: dateFormat,
                caption: caption, summaryValue: summary)
            .opacity(series == nil ? 0.4 : 1)
            .overlay { if series == nil { ProgressView() } }
        }
    }

    private func footer(_ series: MetricSeries) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if let average = series.average, let previous = series.previousAverage {
                Text(comparison(average, previous)).font(.subheadline).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if series.sources.count > 1 || source != nil {
                Menu {
                    Picker("Source", selection: $source) {
                        Text("Automatic").tag(SourceID?.none)
                        ForEach(series.sources, id: \.self) { Text(history.sourceName($0)).tag(SourceID?.some($0)) }
                    }
                } label: {
                    HStack(spacing: Space.xs) {
                        Text("Source")
                        Text(source.map(history.sourceName) ?? "Automatic").foregroundStyle(Palette.textPrimary)
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }
                    .font(.subheadline).foregroundStyle(Palette.textSecondary).frame(minHeight: 44)
                }
            }
        }
    }

    // MARK: - Text and scales

    private var isScore: Bool { [.recovery, .strain, .sleep, .energy, .stress].contains(metric) }
    private var usesBars: Bool { metric.isTotal || (metric == .strain && series?.resolution == .daily) || metric == .sleepDuration }
    private var chartUnit: Calendar.Component {
        switch series?.resolution {
        case .intraday: .hour
        case .weekly: .weekOfYear
        default: .day
        }
    }

    private var baselineBand: ClosedRange<Double>? {
        guard let baseline, !metric.isTotal, metric != .heartRate, series?.resolution != .intraday else { return nil }
        return baseline.lower...baseline.upper
    }

    private var domain: ClosedRange<Date>? {
        let interval = series?.resolution == .intraday ? history.timeline.interval(for: days) : history.timeline.calendarInterval(for: days)
        return interval.start...max(interval.end, interval.start.addingTimeInterval(1))
    }

    private var dateFormat: Date.FormatStyle {
        switch series?.resolution {
        case .intraday: .dateTime.hour().minute()
        case .weekly: .dateTime.day().month(.abbreviated).year()
        default: .dateTime.weekday(.abbreviated).day().month(.abbreviated)
        }
    }

    private var summary: String {
        guard let series else { return " " }
        // The headline above already shows today's score.
        if series.resolution == .intraday, isScore { return "" }
        return series.average.map { formatter.format($0, for: metric).joined } ?? "–"
    }

    private var caption: String {
        guard let series else { return " " }
        switch series.resolution {
        case .intraday:
            return switch metric {
            case .strain: "Built up over the day"
            case .energy: "Through the day"
            case _ where metric.isTotal: "Total"
            case .stress: "Through the day"
            default: "Average"
            }
        case .daily: return "Daily average, \(series.daysWithData) of \(days.count) days"
        case .weekly: return "Weekly averages, \(series.daysWithData) of \(days.count) days"
        }
    }

    private func comparison(_ average: Double, _ previous: Double) -> String {
        let difference = average - previous
        let text = formatter.format(abs(difference), for: metric)
        let unit = metric == .oxygenSaturation || metric == .sleepEfficiency ? " points" : ""
        guard abs(difference) >= abs(previous) * 0.01, text.value != "0" else { return "About the same as the \(days.count) days before." }
        // A temperature difference must not be shifted by the 32 degree offset.
        let amount = metric == .wristTemperature
            ? formatter.number(abs(difference) * (formatter.units == .metric ? 1 : 1.8), 1) + (formatter.units == .metric ? " °C" : " °F")
            : text.joined + unit
        return "\(amount) \(difference > 0 ? "higher" : "lower") than the \(days.count) days before."
    }

    private func load() async {
        do {
            let result = try await history.seriesLoader.load(metric, range: range, endingAt: day, source: source)
            guard !Task.isCancelled else { return }
            series = result
            failed = false
        } catch is CancellationError {
        } catch { failed = true }
    }
}

private struct CustomRangeSheet: View {
    let limit: ClosedRange<LocalDay>
    let onApply: (DayRange) -> Void
    @State private var start: Date
    @State private var end: Date
    @Environment(\.dismiss) private var dismiss

    init(range: DayRange, limit: ClosedRange<LocalDay>, onApply: @escaping (DayRange) -> Void) {
        self.limit = limit
        self.onApply = onApply
        _start = State(initialValue: max(range.first, limit.lowerBound).start(in: .current))
        _end = State(initialValue: min(range.last, limit.upperBound).start(in: .current))
    }

    var body: some View {
        NavigationStack {
            PulseForm {
                DatePicker("From", selection: $start, in: limit.lowerBound.start(in: .current)...end, displayedComponents: .date)
                DatePicker("To", selection: $end, in: start...limit.upperBound.start(in: .current), displayedComponents: .date)
            }
            .navigationTitle("Custom range").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Show") {
                        onApply(DayRange(LocalDay(start, in: .current), LocalDay(end, in: .current)))
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium])
    }
}
