import PulseCore
import PulseMetrics

/// The words a report uses, shared by the screen and the image.
enum ReportText {
    static func title(_ data: ReportData) -> String {
        switch data.period {
        case .week: data.range.shortTitle
        case .month: data.range.first.chartDate.formatted(.dateTime.month(.wide).year())
        }
    }

    static func noun(_ period: ReportPeriod) -> String { period == .week ? "week" : "month" }

    static func basis(_ data: ReportData) -> String {
        "Based on \(data.recordedDays) of \(data.range.count) days"
    }

    /// Change against the period before, or why there is none.
    static func change(_ comparison: PeriodReport.Comparison, period: ReportPeriod, formatter: MetricFormatter) -> String {
        guard let change = comparison.change else { return "Too few days to compare" }
        return "\(TrendText.delta(change, metric: comparison.metric, formatter: formatter)) the \(noun(period)) before"
    }

    static func averageTitle(_ metric: MetricID) -> String {
        metric == .sleepDuration ? "Time asleep" : metric.title
    }

    static func highlight(_ highlight: PeriodReport.Highlight, formatter: MetricFormatter) -> (title: String, detail: String) {
        let title = switch highlight.metric {
        case .recovery: "Highest recovery"
        case .sleepDuration: "Longest sleep"
        case .steps: "Most steps"
        case .strengthVolume: "Most strength volume"
        default: "Highest \(highlight.metric.title.lowercased())"
        }
        let day = highlight.day.chartDate.formatted(.dateTime.weekday(.wide).day().month(.abbreviated))
        return (title, "\(formatter.format(highlight.value, for: highlight.metric).joined) on \(day)")
    }

    static func clock(_ minutes: Double) -> String {
        JournalLogic.clockDate(minutes: Int(minutes.rounded()) % 1440).formatted(date: .omitted, time: .shortened)
    }
}
