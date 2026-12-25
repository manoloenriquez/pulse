import Foundation
import PulseCore

public enum HRVAnalyzer {
    public struct Options: Sendable, Hashable {
        public let minimumPairs: Int
        public let maximumArtifactFraction: Double

        public init(minimumPairs: Int = 120, maximumArtifactFraction: Double = 0.20) {
            self.minimumPairs = max(1, minimumPairs)
            self.maximumArtifactFraction = clamp(maximumArtifactFraction)
        }
        public static let morning = Options(minimumPairs: 45)
    }

    private struct Window {
        var moments = Statistics.Moments()
        var total = 0, pairs = 0
        var squared = 0.0
        var last: Double?

        mutating func include(_ beat: Double?, adjacent: Bool) {
            total += 1
            defer { last = beat }
            guard let beat else { return }
            moments.add(beat)
            if adjacent, let last {
                squared += (last - beat) * (last - beat)
                pairs += 1
            }
        }

        func reading(_ options: Options) -> HRVReading? {
            guard pairs >= options.minimumPairs else { return nil }
            let fraction = (Double(total) - moments.n) / Double(total)
            guard fraction <= options.maximumArtifactFraction else { return nil }
            return HRVReading(rmssd: sqrt(squared / Double(pairs)), sdnn: sqrt(max(0, moments.variance)),
                              validPairs: pairs, artifactFraction: fraction)
        }
    }

    public static func reading(runs: [RRRun], options: Options = Options()) -> HRVReading? {
        readings(runs, options: options)[0]
    }

    public static func morning(runs: [RRRun]) -> HRVReading? {
        guard let first = runs.min(by: { $0.start < $1.start }),
              let end = runs.map(\.end).max(),
              (60...300).contains(end.timeIntervalSince(first.start)),
              runs.allSatisfy({ $0.recordingID == first.recordingID }) else { return nil }
        return reading(runs: runs, options: .morning)
    }

    public static func overnight(runs: [RRRun], sleep: SleepSession) -> HRVReading? {
        guard !sleep.isNap, (sleep.asleepDuration ?? 0) > 0 else { return nil }
        let awake = sleep.stages.filter { !$0.stage.isAsleep && $0.end > $0.start }
            .map { DateInterval(start: $0.start, end: $0.end) }
        let windows = readings(runs, interval: sleep.interval, width: 300, excluded: awake)
        let usable = windows.values
        guard usable.count >= 3, let median = Statistics.median(usable.map(\.rmssd)) else { return nil }
        return HRVReading(rmssd: median, sdnn: Statistics.median(usable.compactMap(\.sdnn)),
                          validPairs: usable.reduce(0) { $0 + $1.validPairs },
                          artifactFraction: usable.map(\.artifactFraction).sorted().reduce(0, +) / Double(usable.count))
    }

    /// One pass per uninterrupted stretch. The bounded neighbour list is independent of day length.
    static func readings(_ runs: [RRRun], options: Options = Options(), interval: DateInterval? = nil,
                         width: Double = 300, excluded: [DateInterval] = []) -> [Int: HRVReading] {
        guard let source = runs.first?.sourceID, runs.allSatisfy({ $0.sourceID == source }) else { return [:] }
        var windows = [Int: Window]()
        var stretch = [Double]()
        var start = Date.distantPast
        var exclusion = 0
        func flush() {
            defer { stretch.removeAll(keepingCapacity: true) }
            var elapsed = 0.0, previous: Int?
            var neighbours = [Double]()
            neighbours.reserveCapacity(10)
            for (i, beat) in stretch.enumerated() {
                let time = start.addingTimeInterval(elapsed / 1000)
                if beat.isFinite, beat > 0 { elapsed += beat }
                let stop = start.addingTimeInterval(elapsed / 1000)
                var key = 0
                if let interval {
                    let offset = time.timeIntervalSince(interval.start)
                    guard offset >= 0, time < interval.end, offset < 1e9 else { previous = nil; continue }
                    key = Int(offset / width)
                    guard Double(key + 1) * width <= interval.duration,
                          stop <= interval.start.addingTimeInterval(Double(key + 1) * width) else {
                        previous = nil
                        continue
                    }
                    while exclusion < excluded.count && excluded[exclusion].end <= time { exclusion += 1 }
                    if exclusion < excluded.count && excluded[exclusion].start < stop { previous = nil; continue }
                }
                var valid = (300...2000).contains(beat)
                if valid {
                    neighbours.removeAll(keepingCapacity: true)
                    for j in max(0, i - 5)...min(stretch.count - 1, i + 5) where j != i {
                        let x = stretch[j]
                        if (300...2000).contains(x) { neighbours.append(x) }
                    }
                    if !neighbours.isEmpty {
                        // Reuse the same tiny buffer for all beats instead of allocating per median.
                        neighbours.sort()
                        let middle = neighbours.count / 2
                        let median = (neighbours[middle] + neighbours[(neighbours.count - 1) / 2]) / 2
                        valid = abs(beat - median) <= median * 0.2
                    }
                }
                windows[key, default: Window()].include(valid ? beat : nil, adjacent: previous == key)
                previous = key
            }
        }
        var prior: RRRun?
        for run in runs.sorted(by: { $0.start < $1.start }) {
            if let prior, run.recordingID != prior.recordingID || prior.sequence == Int.max ||
                run.sequence != prior.sequence + 1 || abs(run.start.timeIntervalSince(prior.end)) > 0.0011 ||
                run.milliseconds.isEmpty {
                flush()
            }
            if stretch.isEmpty { start = run.start }
            stretch.append(contentsOf: run.milliseconds.lazy.map(Double.init))
            prior = run
        }
        flush()
        return windows.compactMapValues { $0.reading(options) }
    }
}

extension HeartRateBucket {
    var usable: Bool { count > 0 && duration.isFinite && duration > 0 && average > 0 && average < 1_000 }
}

public enum RestingHeartRate {
    public static func estimate(buckets: [HeartRateBucket], sleep: SleepSession) -> Double? {
        guard !sleep.isNap, (sleep.asleepDuration ?? 0) >= 10_800,
              sleep.interval.duration < 1e7, let source = buckets.first?.sourceID else { return nil }
        let size = Int(sleep.interval.duration / 60)
        var rates = [Int: Double]()
        var stage = 0
        for b in buckets where b.usable && b.sourceID == source && b.start >= sleep.start && b.start < sleep.end {
            if !sleep.stages.isEmpty {
                while stage < sleep.stages.count && sleep.stages[stage].end <= b.start { stage += 1 }
                guard stage < sleep.stages.count, sleep.stages[stage].stage.isAsleep,
                      sleep.stages[stage].start <= b.start else { continue }
            }
            let index = Int(b.start.timeIntervalSince(sleep.start) / 60)
            if index < size { rates[index] = b.average }
        }
        guard rates.count >= 180 else { return nil }
        var sum = 0.0, count = 0, best: Double?
        for i in 0..<size {
            if let x = rates[i] { sum += x; count += 1 }
            if let x = rates[i - 30] { sum -= x; count -= 1 }
            if i >= 29, count >= 20 {
                let mean = sum / Double(count)
                best = min(best ?? mean, mean)
            }
        }
        return best
    }
}

public enum HeartRateZoneModel {
    public static func zones(profile: UserProfile, restingHeartRate: Double?, on date: Date) -> HeartRateZones? {
        guard let rest = restingHeartRate ?? profile.manualRestingHeartRate,
              let maximum = profile.manualMaximumHeartRate ?? profile.age(on: date).flatMap({
                  (0...130).contains($0) ? 208 - 0.7 * $0 : nil
              }), rest > 0, maximum > rest, maximum < 1_000 else { return nil }
        return HeartRateZones(lowerBounds: (5...9).map { rest + (maximum - rest) * Double($0) / 10 },
                              resting: rest, maximum: maximum, isMaximumEstimated: profile.manualMaximumHeartRate == nil)
    }
}
