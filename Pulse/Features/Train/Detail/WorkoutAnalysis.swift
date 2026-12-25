import Foundation
import PulseCore
import PulseMetrics
import PulseServices
import PulseStore

/// Everything a finished workout shows, worked out once and away from the main thread.
nonisolated struct WorkoutAnalysis: Sendable {
    struct Point: Sendable {
        var date: Date
        var value: Double
        var low: Double?
        var high: Double?
        var segment = 0
    }

    /// A best reached in this workout, next to the best before it.
    struct Best: Sendable, Identifiable {
        var record: PersonalRecord
        var before: Double?
        var id: String { record.id }
    }

    var workout: Workout
    /// The record together with what its route tells and the record does not say.
    var shown: Workout
    var runs: [SnowAnalysis.Run] = []
    var log = StrengthLog()
    var exercises: [String: Exercise] = [:]
    var route: [[RoutePoint]] = []
    var splits: [Split] = []
    /// Metres per second.
    var speed: [Point] = []
    var elevation: [Point] = []
    var heartRate: [Point] = []
    var strain: StrainScore?
    var zones: HeartRateZones?
    var bests: [Best] = []

    @concurrent static func load(id: UUID, database: PulseDatabase, profile: UserProfile, restingHeartRate: Double?, priority: SourcePriority) async throws -> WorkoutAnalysis? {
        guard let workout = try await database.workout(id: id) else { return nil }
        var result = WorkoutAnalysis(workout: workout, shown: workout)

        let sets = try await database.sets(for: id)
        if !sets.isEmpty {
            result.log = StrengthLog(sets: sets)
            result.exercises = Dictionary(try await database.exercises().map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
            result.bests = await bests(for: sets, workoutID: id, database: database)
        }

        let points = try await database.route(for: id).filter { $0.timestamp >= workout.start && $0.timestamp <= workout.end }
        if points.count > 1 {
            let track = RouteTrack(stored: points, start: workout.start, pauses: workout.pauses, activity: workout.activity)
            result.route = track.segments.map { RouteGeometry.thinned($0, to: 1_500) }
            var described = workout
            track.describe(&described)
            result.shown.fillGaps(from: described)
            if workout.activity.profile.isDownhill {
                result.runs = SnowAnalysis(track).runs
            } else if workout.activity.profile.rate != nil {
                result.splits = track.splits(every: profile.units.splitMeters, until: workout.activeDuration, recorded: workout.distanceMeters)
            }
            result.speed = speeds(track.samples, over: max(20, workout.activeDuration / 90), scale: track.scale(toRecorded: workout.distanceMeters))
            if track.hasAltitude { result.elevation = elevations(track.samples) }
        }

        let span = DateInterval(start: workout.start.addingTimeInterval(-60), end: max(workout.start, workout.end))
        let buckets = try await database.heartRateMinutes(in: span, priority: priority).clipped(to: workout.interval)
        result.heartRate = heartRate(buckets)
        result.zones = HeartRateZoneModel.zones(profile: profile, restingHeartRate: restingHeartRate, on: workout.start)
        if let zones = result.zones { result.strain = StrainModel.workoutStrain(buckets: buckets, pauses: workout.pauses, zones: zones, sex: profile.sex) }
        return result
    }

    /// Bests reached by `sets`. Only the highest of each kind counts, compared with what stood before the workout.
    @concurrent static func bests(for sets: [ExerciseSet], workoutID: UUID, database: PulseDatabase) async -> [Best] {
        var result: [Best] = []
        var seen: Set<String> = []
        for exercise in sets.map(\.exerciseID) where seen.insert(exercise).inserted {
            guard let stored = try? await database.allCompletedSets(exerciseID: exercise) else { continue }
            let all = stored.filter { $0.workoutID != workoutID } + sets.filter { $0.exerciseID == exercise }
            let own = StrengthMath.personalRecords(sets: all).filter { $0.workoutID == workoutID }
            func best(_ matches: (PersonalRecord.Kind) -> Bool) -> Best? {
                let reached = own.filter { matches($0.kind) }
                // A first time is a benchmark, not a best.
                guard let last = reached.last, let before = reached.first?.previous else { return nil }
                return Best(record: last, before: before)
            }
            let strength = [best { $0 == .heaviestLoad }, best { $0 == .bestE1RM }].compactMap(\.self)
            result += strength.prefix(1)
            if strength.isEmpty, let reps = best({ if case .mostReps(let weight) = $0 { weight ?? 0 == 0 } else { false } }) { result.append(reps) }
        }
        return result
    }

    static func speeds(_ samples: [RouteTrack.Sample], over window: TimeInterval, scale: Double = 1) -> [Point] {
        var result: [Point] = []
        guard var from = samples.first else { return [] }
        for sample in samples.dropFirst() {
            if sample.segment != from.segment { from = sample; continue }
            let time = sample.activeTime - from.activeTime
            guard time >= window else { continue }
            result.append(Point(date: sample.point.timestamp, value: (sample.distance - from.distance) * scale / time, segment: sample.segment))
            from = sample
        }
        return result
    }

    static func elevations(_ samples: [RouteTrack.Sample]) -> [Point] {
        let step = max(1, samples.count / 160)
        return stride(from: 0, to: samples.count, by: step).compactMap { index in
            let sample = samples[index]
            return sample.point.altitude.map { Point(date: sample.point.timestamp, value: $0, segment: sample.segment) }
        }
    }

    /// Minutes, joined into longer steps for very long workouts.
    static func heartRate(_ buckets: [HeartRateBucket]) -> [Point] {
        let step = max(1, buckets.count / 160)
        var points: [Point] = [], segment = 0
        for start in stride(from: 0, to: buckets.count, by: step) {
            let group = buckets[start..<min(start + step, buckets.count)]
            guard let first = group.first else { continue }
            if start > 0, first.start.timeIntervalSince(buckets[start - 1].end) > 90 { segment += 1 }
            let seconds = group.reduce(0) { $0 + $1.duration }
            points.append(Point(date: first.start, value: group.reduce(0) { $0 + $1.average * $1.duration } / max(seconds, 1),
                                low: group.map(\.minimum).min(), high: group.map(\.maximum).max(), segment: segment))
        }
        return points
    }
}
