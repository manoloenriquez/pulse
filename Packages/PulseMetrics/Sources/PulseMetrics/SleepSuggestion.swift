import Foundation
import PulseCore

/// Works out when a night may have started and ended, from heart rate alone.
///
/// This is for people whose sensor records heart rate but no sleep. Lying still while awake looks the same to a heart
/// rate sensor, so the result is always shown as an estimate and gives way to anything that measured sleep.
public enum SleepSuggestion {
    /// A night that is complete enough to use without asking.
    public struct Estimate: Hashable, Sendable {
        public var interval: DateInterval
        /// Asleep, and awake in between. Time without readings between two parts is left out.
        public var stages: [SleepStageInterval]
    }

    /// Where to look for the night that ends on a day, relative to the usual wake time.
    public struct Window: Hashable, Sendable {
        /// Where the readings are taken from. Wide, because usual times are only a guess.
        public var readings: DateInterval
        /// At least half of an estimated night lies in here. Keeps a quiet afternoon from passing for a night.
        public var usual: DateInterval
        /// The calendar day the night has to end on.
        public var wakeDay: DateInterval
        /// Before this, a quiet evening may still be followed by the actual night.
        public var earliest: Date

        public init(day: LocalDay, timeline: TimeZoneTimeline, usualWakeMinutes: Int) {
            let wake = timeline.instant(of: day, minutes: min(max(usualWakeMinutes, 0), 1439))
            readings = DateInterval(start: wake.addingTimeInterval(-13 * 3600), end: wake.addingTimeInterval(9 * 3600))
            usual = DateInterval(start: wake.addingTimeInterval(-10 * 3600), end: wake.addingTimeInterval(3 * 3600))
            wakeDay = timeline.calendarInterval(for: DayRange(day, day))
            earliest = timeline.instant(of: day, minutes: DayStarts(usualWakeMinutes: usualWakeMinutes).fallbackMinutes)
        }
    }

    private static let shortestNight: TimeInterval = 3 * 3600
    /// Shorter calm next to a night is resting, not another part of it.
    private static let shortestPart: TimeInterval = 90 * 60
    private static let longestBreak: TimeInterval = 3600
    private static let mostly = 0.75

    /// - Parameters:
    ///   - buckets: Resolved minute averages covering the night, ascending.
    ///   - restingHeartRate: The user's usual resting rate, if known.
    /// - Returns: The longest calm stretch of at least three hours, or `nil`. For the user to confirm.
    public static func night(buckets: [HeartRateBucket], restingHeartRate: Double?) -> DateInterval? {
        calmStretches(buckets.filter(\.usable), restingHeartRate: restingHeartRate).filter { $0.duration >= shortestNight }.longest
    }

    /// Stricter than ``night(buckets:restingHeartRate:)``, because nobody checks the result: falling asleep and waking up
    /// both have to be on record, not just the edges of a recording.
    /// - Parameter seenAwake: When the user last had the app open.
    public static func estimate(buckets: [HeartRateBucket], restingHeartRate: Double?, window: Window, seenAwake: Date? = nil) -> Estimate? {
        let usable = buckets.filter(\.usable)
        let parts = calmStretches(usable, restingHeartRate: restingHeartRate, needsReadings: true).filter { $0.duration >= shortestPart }
        // Midnight belongs to the next day.
        func isInWakeDay(_ date: Date) -> Bool { window.wakeDay.start <= date && date < window.wakeDay.end }
        let nights = parts.filter { part in
            part.duration >= shortestNight && isInWakeDay(part.end)
                && (part.intersection(with: window.usual)?.duration ?? 0) >= part.duration / 2
        }
        guard let main = nights.longest, var first = parts.firstIndex(of: main) else { return nil }
        var last = first
        func joins(_ earlier: Int, _ later: Int) -> Bool { parts[later].start.timeIntervalSince(parts[earlier].end) <= longestBreak }
        while first > 0, joins(first - 1, first), window.usual.contains(parts[first - 1].start) { first -= 1 }
        while last + 1 < parts.count, joins(last, last + 1), window.usual.contains(parts[last + 1].start) { last += 1 }
        let interval = DateInterval(start: parts[first].start, end: parts[last].end)

        func recorded(_ start: Date, _ end: Date) -> Double {
            usable.reduce(0) { $0 + max(0, min($1.end, end).timeIntervalSince(max($1.start, start))) }
        }
        let isAwake = recorded(interval.end, interval.end.addingTimeInterval(3600)) >= 30 * 60
            || seenAwake.map { (-300...3600).contains($0.timeIntervalSince(interval.end)) } == true
        guard isAwake, isInWakeDay(interval.end),
              recorded(interval.start.addingTimeInterval(-1800), interval.start) >= 5 * 60,
              recorded(interval.start, interval.end) >= 0.75 * interval.duration else { return nil }

        var stages: [SleepStageInterval] = []
        for part in parts[first...last] {
            if let end = stages.last?.end, recorded(end, part.start) >= part.start.timeIntervalSince(end) / 2 {
                stages.append(SleepStageInterval(stage: .awake, start: end, end: part.start))
            }
            stages.append(SleepStageInterval(stage: .asleepUnspecified, start: part.start, end: part.end))
        }
        return Estimate(interval: interval, stages: stages)
    }

    /// - Parameter needsReadings: Minutes without a reading count against an edge. Otherwise only the readings there are count.
    private static func calmStretches(_ usable: [HeartRateBucket], restingHeartRate: Double?, needsReadings: Bool = false) -> [DateInterval] {
        guard usable.count >= 180 else { return [] }
        let smooth = usable.indices.map { index -> Double in
            // Eleven minutes, but only neighbours that really are close in time.
            let near = usable[max(0, index - 5)...min(usable.count - 1, index + 5)]
                .filter { abs($0.start.timeIntervalSince(usable[index].start)) <= 330 }.map(\.average)
            return Statistics.median(near) ?? usable[index].average
        }
        let sorted = smooth.sorted()
        let floor = sorted[sorted.count / 10]
        // A resting rate from other nights guards against a window that is calm throughout, such as an evening on the sofa.
        let reference = min(floor, restingHeartRate ?? floor)
        let limit = reference * 1.17

        let isCalm = smooth.map { $0 <= limit }

        /// A quiet minute now and then after getting up, or before going to bed, is not sleep. Goes inwards to the first calm minute
        /// that is followed by mostly calm ones for 45 minutes.
        func edge(from first: Int, to last: Int, below limit: Double) -> Int? {
            let step = first <= last ? 1 : -1
            return stride(from: first, through: last, by: step).first { index in
                guard smooth[index] <= limit else { return false }
                let next = stride(from: index, through: last, by: step)
                    .prefix { abs(usable[$0].start.timeIntervalSince(usable[index].start)) < 2700 }
                let calm = next.filter { smooth[$0] <= limit }
                guard needsReadings else { return Double(calm.count) >= mostly * Double(next.count) }
                let span = abs(usable[last].start.timeIntervalSince(usable[index].start)) + usable[index].duration
                return calm.reduce(0) { $0 + usable[$1].duration } >= mostly * min(2700, span)
            }
        }

        var result: [DateInterval] = []
        var first: Int?, last = 0
        func close() {
            defer { first = nil }
            guard let begin = first else { return }
            // Someone calm by day is within the general limit while awake. Then the edges are where the rate crosses the middle
            // between this stretch and the rest.
            let asleep = Statistics.median(Array(smooth[begin...last])) ?? limit
            let awake = Statistics.median(Array(smooth[..<begin] + smooth[(last + 1)...])) ?? .infinity
            let middle = min(limit, max((asleep + awake) / 2, asleep * 1.05))
            guard let start = edge(from: begin, to: last, below: middle), let end = edge(from: last, to: start, below: middle), start < end,
                  Double(isCalm[start...end].count { $0 }) >= mostly * Double(end - start + 1) else { return }
            result.append(DateInterval(start: usable[start].start, end: usable[end].end))
        }
        for index in usable.indices where isCalm[index] {
            // More than 25 restless or unrecorded minutes in a row end the stretch.
            if first != nil, usable[index].start.timeIntervalSince(usable[last].end) > 1500 { close() }
            if first == nil { first = index }
            last = index
        }
        close()
        return result
    }
}

private extension [DateInterval] {
    /// The first of the longest.
    var longest: DateInterval? { self.max { ($0.duration, $1.start) < ($1.duration, $0.start) } }
}
