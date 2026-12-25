import Foundation
import PulseCore
import PulseMetrics

nonisolated enum TrendRange: String, CaseIterable, Identifiable, Sendable {
    case fourWeeks, threeMonths, sixMonths, year
    var id: String { rawValue }
    var days: Int {
        switch self {
        case .fourWeeks: 28
        case .threeMonths: 91
        case .sixMonths: 182
        case .year: 364
        }
    }
    var shortTitle: String {
        switch self {
        case .fourWeeks: "4W"
        case .threeMonths: "3M"
        case .sixMonths: "6M"
        case .year: "1Y"
        }
    }
    var title: String {
        switch self {
        case .fourWeeks: "4 weeks"
        case .threeMonths: "3 months"
        case .sixMonths: "6 months"
        case .year: "12 months"
        }
    }
    /// Longer ranges are drawn as weekly means.
    var isWeekly: Bool { self != .fourWeeks }
}

nonisolated struct TrendPoint: Hashable, Sendable {
    /// The day, or the Monday of the week.
    let day: LocalDay
    let value: Double
    /// Days with data behind the value.
    let days: Int
}

nonisolated struct PeriodComparison: Hashable, Sendable {
    let mean: Double?
    let count: Int
    let previousMean: Double?
    let previousCount: Int
    /// Present only when both periods have data on at least half of their days.
    let change: Double?
}

nonisolated enum TrendsMath {
    static func mean(_ values: [Double]) -> Double? {
        values.isEmpty ? nil : values.reduce(0, +) / Double(values.count)
    }

    static func daily(_ values: [LocalDay: Double], in range: DayRange) -> [TrendPoint] {
        range.days.compactMap { day in values[day].map { TrendPoint(day: day, value: $0, days: 1) } }
    }

    /// Weekly means. A week needs three days of data, or every day of it that lies inside the range
    /// when the range covers fewer than three (the current week on a Monday or Tuesday).
    static func weekly(_ values: [LocalDay: Double], in range: DayRange, minimumDays: Int = 3) -> [TrendPoint] {
        weeks(in: range).compactMap { week in
            let inside = week.days.filter(range.contains)
            let found = inside.compactMap { values[$0] }
            guard let mean = mean(found), found.count >= min(minimumDays, inside.count) else { return nil }
            return TrendPoint(day: week.first, value: mean, days: found.count)
        }
    }

    /// The ISO weeks that touch `range`, oldest first.
    static func weeks(in range: DayRange) -> [DayRange] {
        stride(from: range.first.startOfWeek.ordinal, through: range.last.ordinal, by: 7).map {
            DayRange(LocalDay(ordinal: $0), LocalDay(ordinal: $0 + 6))
        }
    }

    static func points(_ values: [LocalDay: Double], in range: DayRange, weekly isWeekly: Bool) -> [TrendPoint] {
        isWeekly ? weekly(values, in: range) : daily(values, in: range)
    }

    /// Splits wherever a day or week is missing, so that lines never bridge a gap.
    static func segments(_ points: [TrendPoint], step: Int) -> [Int] {
        var segment = 0
        return points.indices.map { index in
            if index > 0, points[index].day - points[index - 1].day > step { segment += 1 }
            return segment
        }
    }

    static func compare(_ values: [LocalDay: Double], current: DayRange, previous: DayRange) -> PeriodComparison {
        let now = current.days.compactMap { values[$0] }
        let before = previous.days.compactMap { values[$0] }
        let mean = mean(now), previousMean = self.mean(before)
        var change: Double?
        if let mean, let previousMean, now.count * 2 >= current.count, before.count * 2 >= previous.count {
            change = mean - previousMean
        }
        return PeriodComparison(mean: mean, count: now.count, previousMean: previousMean, previousCount: before.count, change: change)
    }

    /// The HRV measure the user has most days of. Different measures are never combined.
    static func primaryHRV(_ values: [MetricID: [LocalDay: Double]]) -> MetricID {
        let order: [MetricID] = [.hrvRMSSD, .hrvSDNN, .hrvMorning]
        var best = MetricID.hrvRMSSD, count = 0
        for metric in order where (values[metric]?.count ?? 0) > count {
            best = metric
            count = values[metric]?.count ?? 0
        }
        return best
    }

    struct Load: Hashable, Sendable {
        let day: LocalDay
        let acute: Double
        let chronic: Double
    }

    /// The same weighting as the daily engine: up to 61 days of impulse, at least 14 of them present.
    static func loads(_ impulse: [LocalDay: Double], in range: DayRange) -> [Load] {
        range.days.compactMap { day in
            guard impulse[day] != nil else { return nil }
            let values = DayRange(day - 60, day).days.compactMap { impulse[$0] }
            guard values.count >= 14, let acute = Statistics.ewma(values, timeConstant: 7),
                  let chronic = Statistics.ewma(values, timeConstant: 28) else { return nil }
            return Load(day: day, acute: acute, chronic: chronic)
        }
    }

    /// Number of items in each week of the range, zero included.
    static func countsPerWeek(_ days: [LocalDay], in range: DayRange) -> [TrendPoint] {
        weeks(in: range).map { week in
            let count = days.filter { week.contains($0) && range.contains($0) }.count
            return TrendPoint(day: week.first, value: Double(count), days: week.days.filter(range.contains).count)
        }
    }

    static func sumPerWeek(_ values: [(day: LocalDay, value: Double)], in range: DayRange) -> [TrendPoint] {
        weeks(in: range).map { week in
            let inside = values.filter { week.contains($0.day) && range.contains($0.day) }
            return TrendPoint(day: week.first, value: inside.reduce(0) { $0 + $1.value }, days: inside.count)
        }
    }
}
