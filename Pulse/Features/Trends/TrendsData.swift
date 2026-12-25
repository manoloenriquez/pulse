import Foundation
import PulseCore
import PulseMetrics
import PulseStore

/// Everything the Trends screen draws for one range.
nonisolated struct TrendsData: Sendable {
    struct Lift: Sendable {
        let exerciseID: String
        let name: String
        let points: [TrendPoint]
    }

    var range: DayRange
    var choice: TrendRange
    var values: [MetricID: [LocalDay: Double]] = [:]
    var hrv = MetricID.hrvRMSSD
    var loads: [TrendsMath.Load] = []
    var workoutsPerWeek: [TrendPoint] = []
    var workoutCount = 0
    var volumePerWeek: [TrendPoint] = []
    var topLift: Lift?

    var hasAnything: Bool { !values.isEmpty || workoutCount > 0 }

    static let metrics: Set<MetricID> = [.recovery, .strain, .sleep, .sleepDuration, .hrvRMSSD, .hrvSDNN, .hrvMorning,
                                         .restingHeartRate, .steps, .trainingLoad, .heartRate]

    @concurrent static func load(database: PulseDatabase, choice: TrendRange, today: LocalDay,
                                 timeline: TimeZoneTimeline) async throws -> TrendsData {
        let range = DayRange(endingAt: today, count: choice.days)
        var data = TrendsData(range: range, choice: choice)
        // The previous period for comparisons, and two months of run-in for training load.
        let earliest = min(range.preceding.first, range.first - 60, today - 118)
        data.values = try await database.dailyValues(metrics: metrics, in: DayRange(earliest, today))
        data.hrv = TrendsMath.primaryHRV(data.values.mapValues { $0.filter { range.contains($0.key) } })
        data.loads = TrendsMath.loads(data.values[.trainingLoad] ?? [:], in: range)

        let interval = timeline.interval(for: range)
        let workouts = try await database.countedWorkouts(in: interval)
        let days = workouts.map { timeline.day(for: $0.start) }.filter(range.contains)
        data.workoutCount = days.count
        data.workoutsPerWeek = TrendsMath.countsPerWeek(days, in: range)

        let sets = try await database.countedSets(in: interval).filter { $0.kind == .working && $0.completedAt != nil }
        if !sets.isEmpty {
            let exercises = try await database.exercises()
            data.volumePerWeek = TrendsMath.sumPerWeek(sets.compactMap { set in
                guard let date = set.completedAt else { return nil }
                return (timeline.day(for: date), Double(set.reps ?? 0) * (set.weightKilograms ?? 0))
            }, in: range)
            data.topLift = topLift(sets: sets, exercises: exercises, range: range, timeline: timeline)
        }
        return data
    }

    /// The loaded exercise trained in the most sessions, with its best estimated one-rep max per week.
    private static func topLift(sets: [ExerciseSet], exercises: [Exercise], range: DayRange,
                                timeline: TimeZoneTimeline) -> Lift? {
        var best: [String: [LocalDay: Double]] = [:]
        var sessions: [String: Set<UUID>] = [:]
        for set in sets {
            guard let date = set.completedAt, let weight = set.weightKilograms, let reps = set.reps,
                  let estimate = StrengthMath.e1RM(weightKilograms: weight, reps: reps) else { continue }
            let day = timeline.day(for: date)
            best[set.exerciseID, default: [:]][day] = max(estimate, best[set.exerciseID]?[day] ?? 0)
            sessions[set.exerciseID, default: []].insert(set.workoutID)
        }
        guard let top = sessions.max(by: { ($0.value.count, $1.key) < ($1.value.count, $0.key) })?.key,
              let daily = best[top] else { return nil }
        let points = TrendsMath.weeks(in: range).compactMap { week -> TrendPoint? in
            let found = week.days.compactMap { daily[$0] }
            return found.max().map { TrendPoint(day: week.first, value: $0, days: found.count) }
        }
        return Lift(exerciseID: top, name: exercises.first { $0.id == top }?.name ?? "Top lift", points: points)
    }
}
