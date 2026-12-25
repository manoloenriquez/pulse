import Foundation
import PulseCore

func union(_ intervals: [DateInterval]) -> [DateInterval] {
    var merged = [DateInterval]()
    for span in intervals.sorted(by: { $0.start < $1.start }) where span.duration > 0 {
        if let last = merged.last, last.end >= span.start {
            merged[merged.count - 1] = DateInterval(start: last.start, end: max(last.end, span.end))
        } else { merged.append(span) }
    }
    return merged
}

func overlap(_ span: DateInterval, _ exclusions: [DateInterval]) -> Double {
    exclusions.reduce(0) { $0 + ($1.intersection(with: span)?.duration ?? 0) }
}

extension DayInputs {
    var minutes: [HeartRateBucket] {
        heartRate.compactMap { b in
            guard b.usable, b.start < end, b.end > interval.start else { return nil }
            var minute = b
            minute.start = max(b.start, interval.start)
            minute.duration = min(end, b.start.addingTimeInterval(min(60, b.duration))).timeIntervalSince(minute.start)
            return minute.duration > 0 ? minute : nil
        }
    }
}

public enum StrainModel {
    public static func trimp(reserveFraction: Double, minutes: Double, sex: PhysiologicalSex) -> Double {
        guard reserveFraction.isFinite, minutes.isFinite, minutes > 0, reserveFraction >= 0.30 else { return 0 }
        let x = min(1, reserveFraction)
        let male = 0.64 * x * exp(1.92 * x)
        let female = 0.86 * x * exp(1.67 * x)
        let rate = sex == .male ? male : sex == .female ? female : (male + female) / 2
        return min(Double.greatestFiniteMagnitude, minutes * rate)
    }

    public static func score(trimp: Double) -> Double {
        100 * -expm1(-max(0, trimp) / 150)
    }

    public struct Accumulator: Sendable {
        private let zones: HeartRateZones
        private let sex: PhysiologicalSex
        private var zoneSeconds = [Double](repeating: 0, count: 5)
        private var weighted = 0.0, maximum = 0.0, impulse = 0.0
        public private(set) var seconds = 0.0

        public init(zones: HeartRateZones, sex: PhysiologicalSex) {
            self.zones = zones
            self.sex = sex
        }

        /// Append one resolved, non-overlapping bucket. Pauses may overlap each other.
        public mutating func add(_ bucket: HeartRateBucket, pauses: [DateInterval] = []) {
            guard bucket.usable, zones.maximum > zones.resting, zones.maximum.isFinite,
                  zones.resting > 0, zones.lowerBounds.count == 5 else { return }
            let span = DateInterval(start: bucket.start, duration: min(60, bucket.duration))
            let length = span.duration - overlap(span, union(pauses))
            guard length > 0 else { return }
            let x = (bucket.average - zones.resting) / (zones.maximum - zones.resting)
            impulse += StrainModel.trimp(reserveFraction: x, minutes: length / 60, sex: sex)
            if let zone = zones.zone(for: bucket.average) { zoneSeconds[zone - 1] += length }
            weighted += bucket.average * length
            maximum = max(maximum, bucket.average, bucket.maximum.isFinite ? bucket.maximum : bucket.average)
            seconds += length
        }

        public var score: StrainScore? {
            guard seconds > 0 else { return nil }
            return StrainScore(score: StrainModel.score(trimp: impulse), trimp: impulse, zoneSeconds: zoneSeconds,
                               averageHeartRate: weighted / seconds, maximumHeartRate: maximum)
        }
    }

    public static func workoutStrain(buckets: [HeartRateBucket], pauses: [DateInterval], zones: HeartRateZones,
                                     sex: PhysiologicalSex) -> StrainScore? {
        var accumulator = Accumulator(zones: zones, sex: sex)
        for bucket in buckets { accumulator.add(bucket, pauses: pauses) }
        return accumulator.score
    }

    public static func daily(_ day: DayInputs, zones: HeartRateZones?, restingSource: SourceID? = nil) -> Derived<StrainScore> {
        let minutes = day.minutes
        guard !minutes.isEmpty else { return .unavailable(day.inProgress ? .notYet : .missingInputs([.heartRate])) }
        guard let zones else { return .unavailable(.profileIncomplete) }
        var accumulator = Accumulator(zones: zones, sex: day.profile.sex)
        for bucket in minutes { accumulator.add(bucket) }
        let duration = day.end.timeIntervalSince(day.interval.start)
        guard let score = accumulator.score, duration > 0 else { return .unavailable(day.absent) }
        let coverage = clamp(accumulator.seconds / duration)
        let workouts = day.workouts.filter { $0.start < day.end && $0.end > day.interval.start }
        let recorded = workouts.filter { workout in
            let pauses = union(workout.pauses)
            return minutes.contains { b in
                guard let span = workout.interval.intersection(with: DateInterval(start: b.start, duration: b.duration))
                else { return false }
                return span.duration > overlap(span, pauses)
            }
        }
        guard coverage >= 0.25 || !recorded.isEmpty else {
            return .unavailable(.insufficientCoverage(fraction: coverage))
        }
        var notes = ["Only recorded heart rate contributes. Strength volume is reported separately."]
        if zones.isMaximumEstimated { notes.append("Your maximum heart rate was estimated from age.") }
        if recorded.count < workouts.count { notes.append("Some workouts had no recorded heart rate.") }
        if day.inProgress { notes.append("This includes only the day so far.") }
        let sources = minutes.map(\.sourceID) + [restingSource].compactMap { $0 }
        let limit = min(confidence(coverage), zones.isMaximumEstimated ? .medium : .high)
        return .available(score, provenance("strain/1", sources, day.asOf, coverage, limit, notes))
    }
}

public enum TrainingLoadModel {
    public static func load(today: DailySummary, history: [DailySummary]) -> Derived<TrainingLoad> {
        let previous = history.filter { $0.day < today.day && $0.day >= today.day - 60 }
        let rows = previous + [today]
        let values = rows.compactMap { $0.strain.value?.trimp }.filter { $0 >= 0 && $0.isFinite }
        guard values.count >= 14, let acute = Statistics.ewma(values, timeConstant: 7),
              let chronic = Statistics.ewma(values, timeConstant: 28) else {
            return .unavailable(.calibrating(have: values.count, need: 14))
        }
        let band = today.recovery.value?.band
        let factor = band == .low ? 0.6 : band == .high ? 1.25 : 1
        let target = StrainModel.score(trimp: chronic * factor)
        let load = TrainingLoad(acute: acute, chronic: chronic, targetLower: target * 0.8,
                                targetUpper: min(100, target * 1.2))
        var notes = ["Days without a strain score are skipped."]
        if band == nil { notes.append("Without recovery, your range uses your usual load alone.") }
        let coverage = Double(values.count) / 61
        let sources = rows.flatMap { $0.strain.provenance?.sourceIDs ?? [] } + (today.recovery.provenance?.sourceIDs ?? [])
        return .available(load, provenance("load/1", sources, today.computedAt, coverage,
                                           min(confidence(coverage), today.recovery.provenance?.confidence ?? .low), notes))
    }
}
