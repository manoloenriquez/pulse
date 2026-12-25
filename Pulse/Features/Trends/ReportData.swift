import Foundation
import PulseCore
import PulseMetrics
import PulseStore

/// One week or month, ready to show and share.
nonisolated struct ReportData: Sendable {
    struct Activity: Sendable, Identifiable {
        let title: String
        let count: Int
        let minutes: Double
        var id: String { title }
    }

    struct Strength: Sendable {
        let sets: Int
        let sessions: Int
        let volume: Double
        /// `nil` when the period before had no strength sets.
        let previousVolume: Double?
    }

    struct Sleep: Sendable {
        let nights: Int
        let averageMinutes: Double
        let nightsMeetingNeed: Int
        /// Minutes after local midnight.
        let bedtime: Double?
        let wake: Double?
    }

    let period: ReportPeriod
    var report: PeriodReport
    var today: LocalDay
    var values: [MetricID: [LocalDay: Double]] = [:]
    var hrv = MetricID.hrvRMSSD
    var activities: [Activity] = []
    var workoutCount = 0
    var workoutMinutes = 0.0
    var strength: Strength?
    var sleep: Sleep?
    var findings: [HabitAssociation] = []

    var range: DayRange { report.range }
    var isInProgress: Bool { range.contains(today) && today < range.last }
    /// Days of the period that have already begun.
    var elapsedDays: [LocalDay] { range.days.filter { $0 <= today } }
    var recordedDays: Int { report.coverage.filter { $0.day <= today && !$0.metrics.isEmpty }.count }
    var isEmpty: Bool { recordedDays == 0 && workoutCount == 0 }

    func comparison(_ metric: MetricID) -> PeriodReport.Comparison? {
        report.comparisons.first { $0.metric == metric && $0.mean != nil }
    }

    /// The day `offset` periods before the one containing `today`.
    static func anchor(_ period: ReportPeriod, offset: Int, today: LocalDay) -> LocalDay {
        switch period {
        case .week: return today - 7 * offset
        case .month:
            var start = today.startOfMonth
            for _ in 0..<max(0, offset) { start = (start - 1).startOfMonth }
            return start
        }
    }

    static func range(_ period: ReportPeriod, containing day: LocalDay) -> DayRange {
        switch period {
        case .week: DayRange(day.startOfWeek, day.startOfWeek + 6)
        case .month: DayRange(day.startOfMonth, (day.startOfMonth + 32).startOfMonth - 1)
        }
    }

    static func sleepSummary(_ nights: [SleepSummary]) -> Sleep? {
        guard !nights.isEmpty else { return nil }
        return Sleep(nights: nights.count,
                     averageMinutes: nights.reduce(0) { $0 + $1.asleepMinutes } / Double(nights.count),
                     nightsMeetingNeed: nights.filter { $0.asleepMinutes + $0.napMinutes >= $0.needMinutes }.count,
                     bedtime: clockMean(nights.map(\.bedtimeLocalMinutes)),
                     wake: clockMean(nights.map(\.wakeLocalMinutes)))
    }

    /// Mean on a 24-hour circle, so that 23:50 and 00:10 average to midnight.
    static func clockMean(_ minutes: [Double]) -> Double? {
        guard !minutes.isEmpty else { return nil }
        let angles = minutes.map { $0 / 1440 * 2 * .pi }
        let x = angles.reduce(0) { $0 + cos($1) }, y = angles.reduce(0) { $0 + sin($1) }
        guard hypot(x, y) > 1e-6 else { return nil }
        let value = atan2(y, x) / (2 * .pi) * 1440
        return value < 0 ? value + 1440 : value
    }

    @concurrent static func load(database: PulseDatabase, period: ReportPeriod, containing day: LocalDay,
                                 today: LocalDay, timeline: TimeZoneTimeline) async throws -> ReportData {
        let range = range(period, containing: day)
        let previous = period == .week ? range.preceding : self.range(.month, containing: range.first - 1)
        let summaries = try await database.summaries(in: DayRange(previous.first, range.last))
        let report = period == .week ? ReportBuilder.weekly(containing: day, summaries: summaries)
            : ReportBuilder.monthly(containing: day, summaries: summaries)
        var data = ReportData(period: period, report: report, today: today)
        for summary in summaries where range.contains(summary.day) {
            for (metric, value) in summary.values { data.values[metric, default: [:]][summary.day] = value }
        }
        data.hrv = TrendsMath.primaryHRV(data.values)
        data.sleep = sleepSummary(summaries.filter { range.contains($0.day) }.compactMap(\.sleep.value))

        let workouts = try await database.countedWorkouts(in: timeline.interval(for: range))
            .filter { range.contains(timeline.day(for: $0.start)) }
        data.workoutCount = workouts.count
        data.workoutMinutes = workouts.reduce(0) { $0 + $1.activeDuration / 60 }
        data.activities = Dictionary(grouping: workouts, by: \.activity.title).map { title, items in
            Activity(title: title, count: items.count, minutes: items.reduce(0) { $0 + $1.activeDuration / 60 })
        }
        .sorted { ($0.minutes, $1.title) > ($1.minutes, $0.title) }

        let sets = try await workingSets(database, timeline.interval(for: range))
        if !sets.isEmpty {
            let before = try await workingSets(database, timeline.interval(for: previous))
            data.strength = Strength(sets: sets.count, sessions: Set(sets.map(\.workoutID)).count,
                                     volume: StrengthMath.volume(sets: sets),
                                     previousVolume: before.isEmpty ? nil : StrengthMath.volume(sets: before))
        }
        data.findings = Array(InsightsLogic.sections(
            try await InsightsLoader.load(database: database, endingAt: min(range.last, today))).findings.prefix(3))
        return data
    }

    @concurrent private static func workingSets(_ database: PulseDatabase, _ interval: DateInterval) async throws -> [ExerciseSet] {
        try await database.countedSets(in: interval).filter { $0.kind == .working && $0.completedAt != nil }
    }
}
