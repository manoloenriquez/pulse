import Foundation
import PulseCore

/// Runs and lifts of a day on the slopes, found in the altitude of a route.
///
/// The same calculation serves the running workout, its end, a trimmed workout and an imported one, so they never disagree.
/// It looks at the whole day again each time; a long day has some 20,000 points and takes a few milliseconds.
public struct SnowAnalysis: Sendable, Hashable {
    public struct Run: Sendable, Hashable, Identifiable {
        /// 1 for the first.
        public let index: Int
        public let start: Date
        public let end: Date
        /// Metres down.
        public let descent: Double
        /// Metres along the ground.
        public let distance: Double
        /// Seconds in motion. Stops on the slope are left out.
        public let duration: TimeInterval
        /// Metres per second, held for at least three seconds.
        public let maximumSpeed: Double?
        public var id: Int { index }
    }

    public enum Moment: Sendable, Hashable { case descending, onLift, between }

    public private(set) var runs: [Run] = []
    public private(set) var liftTime: TimeInterval = 0
    /// What was going on at the last point.
    public private(set) var moment = Moment.between

    public var descent: Double { runs.reduce(0) { $0 + $1.descent } }
    public var distance: Double { runs.reduce(0) { $0 + $1.distance } }
    public var descentTime: TimeInterval { runs.reduce(0) { $0 + $1.duration } }
    public var maximumSpeed: Double? { runs.compactMap(\.maximumSpeed).max() }

    /// Metres between a high and a low before they count. Less is terrain, or noise in the altitude.
    static let turn = 25.0
    /// Seconds before and after a point that its altitude is averaged over.
    static let smoothing = 8.0
    /// Metres per second along the ground. Slower than the first is standing; a rise slower than the second is a walk uphill.
    static let moving = 0.5, lift = 1.0

    private struct Point {
        let sample: RouteTrack.Sample
        var altitude: Double
        /// Nothing is known about the way from the previous point.
        let isAfterGap: Bool
        var time: TimeInterval { sample.point.timestamp.timeIntervalSinceReferenceDate }
    }

    public init(_ track: RouteTrack) {
        let points = Self.smoothed(track.samples)
        var direction = 0
        for (from, to) in Self.legs(points) {
            let pairs = (from + 1...to).map { (points[$0 - 1], points[$0]) }.filter { !$0.1.isAfterGap }
            var distance = 0.0, time = 0.0, moved = 0.0
            for (a, b) in pairs {
                let meters = b.sample.distance - a.sample.distance, seconds = b.time - a.time
                distance += meters
                if meters >= Self.moving * seconds {
                    time += seconds
                    moved += meters
                }
            }
            if points[to].altitude < points[from].altitude {
                direction = -1
                // What was lost between two stretches happened out of sight, perhaps in a gondola.
                let descent = pairs.reduce(0) { $0 + $1.0.altitude - $1.1.altitude }
                guard descent >= Self.turn else { continue }
                runs.append(Run(index: runs.count + 1, start: points[from].sample.point.timestamp, end: points[to].sample.point.timestamp,
                                descent: descent, distance: distance, duration: time,
                                maximumSpeed: track.maximumSpeed(from: points[from].sample.point.timestamp, to: points[to].sample.point.timestamp)))
            } else {
                direction = time > 0 && moved / time >= Self.lift ? 1 : 0
                if direction == 1 { liftTime += time }
            }
        }
        moment = switch direction {
        case -1: .descending
        case 1: .onLift
        default: .between
        }
    }

    private static func smoothed(_ samples: [RouteTrack.Sample]) -> [Point] {
        var points: [Point] = []
        for sample in samples {
            guard let altitude = sample.point.altitude, altitude.isFinite else { continue }
            let isAfterGap = points.last.map { last in
                // Standing still records no points either, but then the next one is close by.
                last.sample.segment != sample.segment
                    || (sample.point.timestamp.timeIntervalSince(last.sample.point.timestamp) > 20 && sample.distance - last.sample.distance > 60)
            } ?? true
            points.append(Point(sample: sample, altitude: altitude, isAfterGap: isAfterGap))
        }
        var sums = [0.0]
        for point in points { sums.append(sums[sums.count - 1] + point.altitude) }
        var low = 0, high = 0
        let result = points.indices.map { index -> Double in
            if points[index].isAfterGap { (low, high) = (index, index) }
            while points[index].time - points[low].time > smoothing { low += 1 }
            while high + 1 < points.count, !points[high + 1].isAfterGap, points[high + 1].time - points[index].time <= smoothing { high += 1 }
            // As far on one side as on the other, or the average would lean towards the middle of a slope at its ends.
            let reach = min(index - low, high - index)
            return (sums[index + reach + 1] - sums[index - reach]) / Double(2 * reach + 1)
        }
        for index in points.indices { points[index].altitude = result[index] }
        return points
    }

    /// From each high to the next low and back, as indexes. The last one may still be going on.
    private static func legs(_ points: [Point]) -> [(Int, Int)] {
        guard !points.isEmpty else { return [] }
        var legs: [(Int, Int)] = []
        var high = 0, low = 0, direction = 0
        for index in points.indices {
            let altitude = points[index].altitude
            // The last high and the first low: waiting at the top or the bottom belongs to no run.
            if direction >= 0, altitude >= points[high].altitude { high = index }
            if direction <= 0, altitude < points[low].altitude { low = index }
            if direction >= 0, points[high].altitude - altitude >= turn {
                if direction == 1 { legs.append((low, high)) }
                (direction, low) = (-1, index)
            } else if direction <= 0, altitude - points[low].altitude >= turn {
                if direction == -1 { legs.append((high, low)) }
                (direction, high) = (1, index)
            }
        }
        if direction == 1 { legs.append((low, high)) }
        if direction == -1 { legs.append((high, low)) }
        return legs
    }
}

extension RouteTrack {
    /// The highest speed held over three to ten seconds, in metres per second. A single pair of positions would mostly
    /// show how far they were off.
    public func maximumSpeed(from start: Date = .distantPast, to end: Date = .distantFuture) -> Double? {
        var best: Double?
        var last = 0
        for first in samples.indices where samples[first].point.timestamp >= start {
            last = max(last, first)
            while last < samples.count, samples[last].point.timestamp.timeIntervalSince(samples[first].point.timestamp) < 3 { last += 1 }
            guard last < samples.count, samples[last].point.timestamp <= end else { break }
            let time = samples[last].point.timestamp.timeIntervalSince(samples[first].point.timestamp)
            guard time <= 10, samples[last].segment == samples[first].segment else { continue }
            let speed = (samples[last].distance - samples[first].distance) / time
            if speed <= limits.maximumSpeed { best = max(best ?? 0, speed) }
        }
        return best
    }

    /// Writes what this line says about a workout into its record. Values the line cannot tell are left alone.
    public func describe(_ workout: inout Workout) {
        let profile = workout.activity.profile
        if profile.isDownhill {
            // The way up is not skiing, and without altitude the two cannot be told apart.
            let snow = SnowAnalysis(self)
            workout.distanceMeters = snow.runs.isEmpty ? nil : snow.distance
            workout.elevationGainMeters = nil
            workout[.runs] = snow.runs.isEmpty ? nil : Double(snow.runs.count)
            workout[.elevationLoss] = snow.runs.isEmpty ? nil : snow.descent
            workout[.descentTime] = snow.runs.isEmpty ? nil : snow.descentTime
            workout[.liftTime] = snow.liftTime > 0 ? snow.liftTime : nil
            workout[.maximumSpeed] = snow.maximumSpeed
            return
        }
        guard distance > 0 else { return }
        workout.distanceMeters = distance
        workout.elevationGainMeters = hasAltitude ? elevationGain : nil
        if profile.metrics.contains(.elevationLoss) { workout[.elevationLoss] = hasAltitude ? elevationLoss : nil }
        if profile.metrics.contains(.maximumSpeed) { workout[.maximumSpeed] = maximumSpeed() }
    }
}
