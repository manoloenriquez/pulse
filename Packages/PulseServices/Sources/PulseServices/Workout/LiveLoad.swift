import Foundation
import PulseCore
import PulseMetrics

/// Strain so far, from single readings as they arrive.
public struct LiveLoad: Sendable {
    /// A reading stands for the time since the one before it, but never for a longer silence.
    static let longestStep: TimeInterval = 10

    private var accumulator: StrainModel.Accumulator
    private var last: Date?

    public init(zones: HeartRateZones, sex: PhysiologicalSex) {
        accumulator = StrainModel.Accumulator(zones: zones, sex: sex)
    }

    /// Continues from stored minutes, for a session that was recovered.
    public mutating func seed(minutes: [HeartRateBucket], in interval: DateInterval, pauses: [DateInterval]) {
        for bucket in minutes.clipped(to: interval) {
            accumulator.add(bucket, pauses: pauses)
            last = max(last ?? bucket.end, bucket.end)
        }
    }

    public mutating func add(bpm: Double, at date: Date, sourceID: SourceID, pauses: [DateInterval] = []) {
        let gap = last.map { date.timeIntervalSince($0) } ?? .infinity
        guard gap > 0 else { return }
        last = date
        let step = gap <= Self.longestStep ? gap : 1
        accumulator.add(HeartRateBucket(start: date.addingTimeInterval(-step), duration: step, average: bpm, minimum: bpm, maximum: bpm,
                                        count: 1, sourceID: sourceID), pauses: pauses)
    }

    public var score: StrainScore? { accumulator.score }
}

public extension [HeartRateBucket] {
    /// Whole minutes reach past the edges of a workout; this keeps only the part inside.
    func clipped(to interval: DateInterval) -> [HeartRateBucket] {
        compactMap { bucket in
            guard bucket.duration > 0, let part = DateInterval(start: bucket.start, duration: bucket.duration).intersection(with: interval),
                  part.duration > 0 else { return nil }
            var copy = bucket
            copy.start = part.start
            copy.duration = part.duration
            return copy
        }
    }

    /// Time-weighted average and highest reading during a workout, pauses excluded.
    func heartRateSummary(in interval: DateInterval, pauses: [DateInterval]) -> (average: Double, maximum: Double)? {
        var weighted = 0.0, seconds = 0.0, highest = 0.0
        for bucket in clipped(to: interval) where bucket.count > 0 {
            let span = DateInterval(start: bucket.start, duration: bucket.duration)
            let active = span.duration - pauses.reduce(0) { $0 + ($1.intersection(with: span)?.duration ?? 0) }
            guard active > 0 else { continue }
            weighted += bucket.average * active
            seconds += active
            highest = Swift.max(highest, bucket.maximum)
        }
        return seconds > 0 ? (weighted / seconds, highest) : nil
    }
}
