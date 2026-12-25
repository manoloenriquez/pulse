import Foundation
import PulseCore

public struct PeriodReport: Hashable, Sendable {
    public struct Comparison: Hashable, Sendable, Identifiable {
        public let metric: MetricID
        public let mean: Double?
        public let daysCounted: Int
        public let previousMean: Double?
        public let previousDaysCounted: Int
        public let change: Double?
        public var id: MetricID { metric }
    }

    public struct Coverage: Hashable, Sendable, Identifiable {
        public let day: LocalDay
        public let metrics: Set<MetricID>
        public let heartRateFraction: Double?
        public var id: LocalDay { day }
    }

    public struct Highlight: Hashable, Sendable {
        public let day: LocalDay
        public let metric: MetricID
        public let value: Double
        public let text: String
    }

    public let range: DayRange
    public let previousRange: DayRange
    public let comparisons: [Comparison]
    public let coverage: [Coverage]
    public let highlights: [Highlight]
}

public enum ReportBuilder {
    public static func weekly(containing day: LocalDay, summaries: [DailySummary]) -> PeriodReport {
        let week = DayRange(day.startOfWeek, day.startOfWeek + 6)
        return build(week, previous: week.preceding, summaries: summaries)
    }

    public static func monthly(containing day: LocalDay, summaries: [DailySummary]) -> PeriodReport {
        let start = day.startOfMonth
        let month = DayRange(start, (start + 32).startOfMonth - 1)
        return build(month, previous: DayRange((start - 1).startOfMonth, start - 1), summaries: summaries)
    }

    private static func build(_ range: DayRange, previous: DayRange, summaries: [DailySummary]) -> PeriodReport {
        let rows = Dictionary(summaries.map { ($0.day, $0) }, uniquingKeysWith: { _, new in new })
        let current = range.days.compactMap { rows[$0] }, prior = previous.days.compactMap { rows[$0] }
        var comparisons = [PeriodReport.Comparison]()
        for metric in MetricID.allCases {
            let x = current.compactMap { $0.values[metric] }.filter(metric.valid)
            let y = prior.compactMap { $0.values[metric] }.filter(metric.valid)
            if x.isEmpty && y.isEmpty { continue }
            let mean = x.isEmpty ? nil : Statistics.Moments(x).mean
            let before = y.isEmpty ? nil : Statistics.Moments(y).mean
            var difference: Double?
            if let mean, let before, x.count * 2 >= range.count, y.count * 2 >= previous.count {
                difference = mean - before
            }
            comparisons.append(.init(metric: metric, mean: mean, daysCounted: x.count, previousMean: before,
                                     previousDaysCounted: y.count, change: difference))
        }
        let coverage = range.days.map { day in
            let row = rows[day]
            var fraction = row?.strain.provenance?.coverage
            if case .insufficientCoverage(let value) = row?.strain.reason { fraction = value }
            let metrics = row?.values.filter { $0.key.valid($0.value) }.keys
            return PeriodReport.Coverage(day: day, metrics: Set(metrics.map(Array.init) ?? []),
                                         heartRateFraction: fraction.flatMap(finite).map { clamp($0) })
        }
        var highlights = [PeriodReport.Highlight]()
        for metric: MetricID in [.recovery, .sleepDuration, .steps, .strengthVolume] {
            let pairs = current.compactMap { row -> (LocalDay, Double)? in
                guard let value = row.values[metric], metric.valid(value) else { return nil }
                return (row.day, value)
            }
            if let (day, value) = pairs.max(by: { $0.1 < $1.1 }) {
                highlights.append(.init(day: day, metric: metric, value: value,
                                        text: "Your highest recorded \(metric.name) was on \(day)."))
            }
        }
        return PeriodReport(range: range, previousRange: previous, comparisons: comparisons,
                            coverage: coverage, highlights: highlights)
    }
}
