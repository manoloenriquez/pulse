import Foundation
import PulseCore
import PulseMetrics
import PulseStore

/// How much time a chart covers, always ending with the inspected day.
nonisolated enum ChartRange: Hashable {
    case day, week, month, threeMonths, sixMonths, year
    case custom(DayRange)

    static let standard: [ChartRange] = [.day, .week, .month, .threeMonths, .sixMonths, .year]

    var label: String {
        switch self {
        case .day: "D"
        case .week: "W"
        case .month: "M"
        case .threeMonths: "3M"
        case .sixMonths: "6M"
        case .year: "Y"
        case .custom: "Custom"
        }
    }

    var spokenLabel: String {
        switch self {
        case .day: "Day"
        case .week: "Week"
        case .month: "Month"
        case .threeMonths: "3 months"
        case .sixMonths: "6 months"
        case .year: "Year"
        case .custom: "Custom range"
        }
    }

    func days(endingAt day: LocalDay) -> DayRange {
        switch self {
        case .day: DayRange(day, day)
        case .week: DayRange(endingAt: day, count: 7)
        case .month: DayRange(endingAt: day, count: 30)
        case .threeMonths: DayRange(endingAt: day, count: 91)
        case .sixMonths: DayRange(endingAt: day, count: 182)
        case .year: DayRange(endingAt: day, count: 365)
        case .custom(let range): range
        }
    }
}

nonisolated struct MetricSeries: Equatable {
    enum Resolution { case intraday, daily, weekly }

    var points: [ChartPoint] = []
    var resolution = Resolution.daily
    var average: Double?
    var daysWithData = 0
    /// Average of the equally long period before, if it holds enough days to compare.
    var previousAverage: Double?
    /// Sources that measured this metric in the range. More than one makes filtering useful.
    var sources: [SourceID] = []
}

nonisolated extension MetricID {
    /// Whether one day holds more than a single value.
    var hasIntraday: Bool {
        switch self {
        case .heartRate, .strain, .stress, .energy, .steps, .activeEnergy, .respiratoryRate, .oxygenSaturation: true
        default: false
        }
    }

    var isTotal: Bool { [.steps, .activeEnergy, .strengthVolume, .workoutMinutes, .napMinutes].contains(self) }
    var quantityKind: QuantityKind? { QuantityKind(rawValue: rawValue) }
}

/// Reads chart data. Long ranges come from the daily index, never from raw samples.
struct MetricSeriesLoader {
    let database: PulseDatabase
    let timeline: TimeZoneTimeline
    let priority: SourcePriority
    let profile: UserProfile
    let allSources: [SourceID]
    let today: LocalDay
    let now: Date

    @concurrent func load(_ metric: MetricID, range: ChartRange, endingAt day: LocalDay, source: SourceID?) async throws -> MetricSeries {
        let days = range.days(endingAt: day)
        if days.count == 1, metric.hasIntraday { return try await intraday(metric, on: days.first, source: source) }
        return try await daily(metric, in: days, source: source)
    }

    // MARK: - Several days

    private func daily(_ metric: MetricID, in days: DayRange, source: SourceID?) async throws -> MetricSeries {
        var series = MetricSeries()
        let values: [LocalDay: Double]
        let previous = days.preceding
        var before: [LocalDay: Double] = [:]

        if metric == .hrvRMSSD || metric == .hrvSDNN || metric == .restingHeartRate {
            // These keep one value per source, so filtering never mixes devices.
            let summaries = try await database.summaries(in: DayRange(previous.first, days.last))
            series.sources = Self.ordered(summaries.filter { days.contains($0.day) }.flatMap { ($0.sourceValues[metric] ?? [:]).keys })
            func value(_ summary: DailySummary) -> Double? {
                source.map { summary.sourceValues[metric]?[$0] } ?? summary.values[metric]
            }
            let pairs = summaries.compactMap { summary in value(summary).map { (summary.day, $0) } }
            values = Dictionary(pairs.filter { days.contains($0.0) }, uniquingKeysWith: { first, _ in first })
            before = Dictionary(pairs.filter { previous.contains($0.0) }, uniquingKeysWith: { first, _ in first })
        } else {
            values = try await database.dailyValues(metrics: [metric], in: days)[metric] ?? [:]
            before = try await database.dailyValues(metrics: [metric], in: previous)[metric] ?? [:]
        }

        series.daysWithData = values.count
        series.average = Self.mean(Array(values.values))
        // Compare only when both halves are at least half full. Otherwise the difference says more about gaps than about you.
        if values.count * 2 >= days.count, before.count * 2 >= previous.count { series.previousAverage = Self.mean(Array(before.values)) }

        if days.count > 120 {
            series.resolution = .weekly
            let weeks = Dictionary(grouping: values) { $0.key.startOfWeek }
            series.points = weeks.keys.sorted().compactMap { week in
                let numbers = (weeks[week] ?? []).map(\.value)
                guard let mean = Self.mean(numbers) else { return nil }
                return ChartPoint(date: noon(week + 3), value: mean, low: numbers.min(), high: numbers.max())
            }
            series.points = ChartPoint.segmented(series.points, maximumGap: 15 * 86_400)
        } else {
            series.points = values.keys.sorted().compactMap { day in values[day].map { ChartPoint(date: noon(day), value: $0) } }
            series.points = ChartPoint.segmented(series.points, maximumGap: 2.6 * 86_400)
        }
        return series
    }

    // MARK: - One day

    private func intraday(_ metric: MetricID, on day: LocalDay, source: SourceID?) async throws -> MetricSeries {
        let interval = timeline.interval(for: day)
        var series = MetricSeries(resolution: .intraday, daysWithData: 1)
        switch metric {
        case .heartRate:
            let minutes = try await database.heartRateMinutes(in: interval)
            series.sources = Self.ordered(minutes.map(\.sourceID))
            let buckets = try await database.heartRateBuckets(in: interval, bucket: 300, priority: priority(only: source))
            series.points = ChartPoint.segmented(buckets.map {
                ChartPoint(date: $0.start.addingTimeInterval(150), value: $0.average, low: $0.minimum, high: $0.maximum)
            }, maximumGap: 1_200)
            let count = buckets.reduce(0) { $0 + $1.count }
            series.average = count > 0 ? buckets.reduce(0) { $0 + $1.average * Double($1.count) } / Double(count) : nil
        case .strain:
            let summary = try await database.summary(for: day)
            guard let zones = HeartRateZoneModel.zones(
                profile: profile, restingHeartRate: summary?.values[.restingHeartRate] ?? summary?.baselines[.restingHeartRate]?.center,
                on: interval.end) else { break }
            var accumulator = StrainModel.Accumulator(zones: zones, sex: profile.sex)
            var next = interval.start
            for bucket in try await database.heartRateMinutes(in: interval, priority: priority) {
                accumulator.add(bucket)
                guard bucket.start >= next, let score = accumulator.score?.score else { continue }
                series.points.append(ChartPoint(date: bucket.start, value: score))
                next = bucket.start.addingTimeInterval(900)
            }
            if let last = accumulator.score?.score, let end = series.points.last?.date { series.points.append(.init(date: end.addingTimeInterval(60), value: last)) }
            series.average = nil
        case .energy:
            series.points = (try await database.summary(for: day)?.energy.value?.curve ?? []).map { ChartPoint(date: $0.time, value: $0.level) }
        case .stress:
            let estimate = try await database.summary(for: day)?.stress.value
            series.points = ChartPoint.segmented((estimate?.windows ?? []).map {
                ChartPoint(date: $0.start.addingTimeInterval($0.end.timeIntervalSince($0.start) / 2), value: $0.level)
            }, maximumGap: 2_000)
            series.average = estimate?.level
        default:
            guard let kind = metric.quantityKind else { break }
            let samples = try await database.quantities(kind: kind, in: interval).filter { !priority.disabled.contains($0.sourceID) }
            series.sources = Self.ordered(samples.map(\.sourceID))
            let resolved = try await database.resolvedDaily(kind: kind, in: interval, priority: priority)
            let chosen = source ?? resolved?.sourceID
            let shown = samples.filter { $0.sourceID == chosen }
            series.points = shown.map { sample in
                ChartPoint(date: kind.isCumulative ? sample.start : sample.start + sample.end.timeIntervalSince(sample.start) / 2, value: sample.value)
            }
            series.average = kind.isCumulative ? shown.reduce(0) { $0 + $1.value } : Self.mean(shown.map(\.value))
        }
        if series.points.isEmpty { series.daysWithData = 0 }
        return series
    }

    private func priority(only source: SourceID?) -> SourcePriority {
        guard let source else { return priority }
        var copy = priority
        copy.disabled = Set(allSources).subtracting([source])
        return copy
    }

    private func noon(_ day: LocalDay) -> Date { timeline.calendarStart(of: day).addingTimeInterval(43_200) }
    private static func mean(_ values: [Double]) -> Double? { values.isEmpty ? nil : values.reduce(0, +) / Double(values.count) }
    private static func ordered(_ ids: some Sequence<SourceID>) -> [SourceID] { Set(ids).sorted { $0.rawValue < $1.rawValue } }
}

extension HistoryStore {
    var seriesLoader: MetricSeriesLoader {
        MetricSeriesLoader(database: database, timeline: timeline, priority: priority, profile: profile,
                           allSources: Array(sources.keys), today: today, now: currentDate)
    }
}
