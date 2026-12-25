import Foundation
import PulseCore

/// Distance, elevation and splits from GPS points.
///
/// Points arrive in time order. Poor fixes, impossible jumps and jitter while standing still are left out, and
/// nothing is added between two segments: a pause, or a jump that turned out to be real, starts a new segment.
public struct RouteTrack: Sendable, Hashable {
    public struct Sample: Sendable, Hashable {
        public let point: RoutePoint
        /// Points in different segments are not connected.
        public let segment: Int
        /// Seconds since the start of the workout without pauses.
        public let activeTime: TimeInterval
        /// Metres since the start.
        public let distance: Double
        /// Smoothed climb since the start.
        public let climbed: Double
    }

    public enum Outcome: Sendable, Hashable { case added, ignored(Reason) }
    public enum Reason: Sendable, Hashable { case inaccurate, outOfOrder, jump, standingStill }

    public private(set) var samples: [Sample] = []
    public private(set) var distance = 0.0
    public private(set) var elevationGain = 0.0
    public private(set) var elevationLoss = 0.0
    /// False when no point carried an altitude.
    public private(set) var hasAltitude = false

    static let maximumAccuracy = 30.0
    /// Rejected points in a row that agree with each other before the new place is believed.
    static let pointsToConfirmJump = 4
    static let climbThreshold = 3.0

    let limits: Limits
    private var segment = 0
    private var startsSegment = true
    private var suspects: [RoutePoint] = []
    private var smoothedAltitude: Double?
    private var climbReference: Double?
    private var fallReference: Double?

    struct Limits: Sendable, Hashable, Codable {
        /// Metres per second no one reaches in this activity.
        var maximumSpeed: Double
        /// Shortest movement that counts.
        var minimumStep: Double

        init(activity: ActivityType) {
            let profile = activity.profile
            (maximumSpeed, minimumStep) = (profile.maximumSpeed, profile.minimumStep)
        }
    }

    public init(activity: ActivityType) { limits = Limits(activity: activity) }

    /// Rebuilds a track from points that were already accepted when they were recorded, or that another app
    /// supplied. Nothing is dropped; a pause or an impossible speed only breaks the line.
    public init(stored points: [RoutePoint], start: Date, pauses: [DateInterval], activity: ActivityType) {
        self.init(activity: activity)
        let pauses = pauses.sorted { $0.start < $1.start }
        var passed = 0.0, next = 0
        for point in points {
            if let last = samples.last?.point {
                guard point.timestamp > last.timestamp else { continue }
                if point.startsSegment == true || Self.speed(from: last, to: point) > limits.maximumSpeed { breakSegment() }
            }
            while next < pauses.count, pauses[next].end <= point.timestamp {
                passed += pauses[next].duration
                next += 1
                breakSegment()
            }
            commit(point, activeTime: max(0, point.timestamp.timeIntervalSince(start) - passed))
        }
    }

    // MARK: Input

    /// The next accepted point will not be joined to the previous one.
    public mutating func breakSegment() {
        startsSegment = true
        suspects = []
    }

    @discardableResult
    public mutating func add(_ point: RoutePoint, activeTime: TimeInterval) -> Outcome {
        guard point.horizontalAccuracy > 0, point.horizontalAccuracy <= Self.maximumAccuracy else { return .ignored(.inaccurate) }
        guard let last = samples.last?.point else {
            commit(point, activeTime: activeTime)
            return .added
        }
        guard point.timestamp > last.timestamp else { return .ignored(.outOfOrder) }
        if startsSegment {
            commit(point, activeTime: activeTime)
            return .added
        }
        let moved = Self.meters(from: last, to: point)
        // Two fixes can each be off by their accuracy, so a short hop may look fast without being a jump.
        let slack = last.horizontalAccuracy + point.horizontalAccuracy
        if moved > slack, Self.speed(from: last, to: point) > limits.maximumSpeed { return handleJump(point, activeTime: activeTime) }
        suspects = []
        let isStill = point.speed.map { $0 >= 0 && $0 < 0.4 } ?? false
        let threshold = isStill ? max(limits.minimumStep * 2, point.horizontalAccuracy) : max(limits.minimumStep, point.horizontalAccuracy * 0.4)
        guard moved >= threshold else { return .ignored(.standingStill) }
        commit(point, activeTime: activeTime)
        return .added
    }

    private mutating func handleJump(_ point: RoutePoint, activeTime: TimeInterval) -> Outcome {
        if let previous = suspects.last, point.timestamp <= previous.timestamp || Self.speed(from: previous, to: point) > limits.maximumSpeed {
            suspects = []
        }
        suspects.append(point)
        guard suspects.count >= Self.pointsToConfirmJump else { return .ignored(.jump) }
        // The new place is real; the way there is unknown and is not counted.
        breakSegment()
        commit(point, activeTime: activeTime)
        return .added
    }

    private mutating func commit(_ point: RoutePoint, activeTime: TimeInterval) {
        var point = point
        point.startsSegment = nil
        // The precision that is stored, so a restored track equals the original.
        point.timestamp = Date(timeIntervalSince1970: (point.timestamp.timeIntervalSince1970 * 1000).rounded() / 1000)
        point.latitude = (point.latitude * 1e7).rounded() / 1e7
        point.longitude = (point.longitude * 1e7).rounded() / 1e7
        let connected = !startsSegment && !samples.isEmpty
        if startsSegment, !samples.isEmpty { segment += 1 }
        if connected, let last = samples.last?.point { distance += Self.meters(from: last, to: point) }
        climb(point.altitude, connected: connected)
        startsSegment = false
        let time = max(activeTime, samples.last?.activeTime ?? 0)
        samples.append(Sample(point: point, segment: segment, activeTime: (time * 1000).rounded() / 1000, distance: distance, climbed: elevationGain))
    }

    /// Barometer and GPS altitude wander by a metre or two. Only a smoothed rise or fall of three metres counts.
    private mutating func climb(_ altitude: Double?, connected: Bool) {
        guard let altitude, altitude.isFinite else { return }
        hasAltitude = true
        guard connected, let smoothed = smoothedAltitude, let reference = climbReference, let top = fallReference else {
            smoothedAltitude = altitude
            climbReference = altitude
            fallReference = altitude
            return
        }
        let next = smoothed + (altitude - smoothed) * 0.3
        smoothedAltitude = next
        if next < reference {
            climbReference = next
        } else if next - reference >= Self.climbThreshold {
            elevationGain += next - reference
            climbReference = next
        }
        if next > top {
            fallReference = next
        } else if top - next >= Self.climbThreshold {
            elevationLoss += top - next
            fallReference = next
        }
    }

    // MARK: Results

    /// To be stored. Each point tells whether it is joined to the one before.
    public var points: [RoutePoint] {
        samples.indices.map { index in
            var point = samples[index].point
            if index > 0, samples[index].segment != samples[index - 1].segment { point.startsSegment = true }
            return point
        }
    }

    /// Consecutive points of each uninterrupted stretch.
    public var segments: [[RoutePoint]] {
        var result: [[RoutePoint]] = []
        var current: Int?
        for sample in samples {
            if sample.segment != current { result.append([]); current = sample.segment }
            result[result.count - 1].append(sample.point)
        }
        return result
    }

    /// Seconds per metre over roughly the last `window` seconds of movement, or `nil` when standing still.
    public func recentPace(at activeTime: TimeInterval, window: TimeInterval = 30) -> Double? {
        guard let last = samples.last, activeTime - last.activeTime < 12 else { return nil }
        let first = samples.reversed().prefix { $0.segment == last.segment && activeTime - $0.activeTime <= window }.last ?? last
        let time = last.activeTime - first.activeTime, moved = last.distance - first.distance
        guard time >= 8, moved >= 10 else { return nil }
        return time / moved
    }

    /// How far the recorded distance is from this line, as a factor. Another app may measure with a foot pod or
    /// smooth the line differently; its total is the one shown, so splits and pace follow it. 1 when the two are
    /// too far apart to describe the same movement.
    public func scale(toRecorded recorded: Double?) -> Double {
        guard let recorded, recorded > 0, distance > 0 else { return 1 }
        let scale = recorded / distance
        return (0.8...1.25).contains(scale) ? scale : 1
    }

    /// Splits of `length` metres in active time. The unfinished one at the end is marked partial.
    public func splits(every length: Double, until activeTime: TimeInterval? = nil, recorded: Double? = nil) -> [Split] {
        let scale = scale(toRecorded: recorded)
        guard scale == 1 else {
            return splits(every: length / scale, until: activeTime).map {
                Split(index: $0.index, distance: $0.distance * scale, duration: $0.duration, elevationGain: $0.elevationGain, isPartial: $0.isPartial)
            }
        }
        guard length > 0, let end = samples.last, end.distance > 0 else { return [] }
        var splits: [Split] = []
        var startTime = 0.0, startClimb = 0.0, boundary = length
        for (previous, sample) in zip(samples, samples.dropFirst()) {
            while sample.distance >= boundary, sample.distance > previous.distance {
                let share = (boundary - previous.distance) / (sample.distance - previous.distance)
                let time = previous.activeTime + share * (sample.activeTime - previous.activeTime)
                let climb = previous.climbed + share * (sample.climbed - previous.climbed)
                splits.append(Split(index: splits.count + 1, distance: length, duration: time - startTime, elevationGain: climb - startClimb, isPartial: false))
                (startTime, startClimb) = (time, climb)
                boundary += length
            }
        }
        let rest = end.distance - (boundary - length)
        if rest >= 1 {
            splits.append(Split(index: splits.count + 1, distance: rest, duration: max(0, max(activeTime ?? 0, end.activeTime) - startTime),
                                elevationGain: end.climbed - startClimb, isPartial: true))
        }
        return splits
    }

    // MARK: Geometry

    static func speed(from a: RoutePoint, to b: RoutePoint) -> Double {
        let time = b.timestamp.timeIntervalSince(a.timestamp)
        return time > 0 ? meters(from: a, to: b) / time : .infinity
    }

    /// Great-circle distance (haversine).
    public static func meters(from a: RoutePoint, to b: RoutePoint) -> Double {
        let radians = Double.pi / 180
        let dLat = (b.latitude - a.latitude) * radians, dLon = (b.longitude - a.longitude) * radians
        let h = sin(dLat / 2) * sin(dLat / 2) + cos(a.latitude * radians) * cos(b.latitude * radians) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * 6_371_008.8 * asin(min(1, h.squareRoot()))
    }
}

public struct Split: Sendable, Hashable, Identifiable {
    /// 1 for the first.
    public let index: Int
    public let distance: Double
    /// Active seconds, so a pause never makes a split look slow.
    public let duration: TimeInterval
    public let elevationGain: Double
    public let isPartial: Bool
    public var id: Int { index }
    public var secondsPerMeter: Double { distance > 0 ? duration / distance : 0 }
}

/// Stored as one packed blob: the running workout is saved every few seconds, and hours of points as individual
/// records would be far larger than the numbers they hold.
extension RouteTrack: Codable {
    private enum CodingKeys: String, CodingKey { case limits, epoch, packed }
    private static let stride = 36

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        limits = try container.decode(Limits.self, forKey: .limits)
        let epoch = try container.decode(Int64.self, forKey: .epoch)
        let data = try container.decode(Data.self, forKey: .packed)
        guard data.count.isMultiple(of: Self.stride) else {
            throw DecodingError.dataCorruptedError(forKey: .packed, in: container, debugDescription: "Unexpected length")
        }
        var reader = PackedReader(bytes: [UInt8](data))
        for _ in 0..<(data.count / Self.stride) {
            let time = Int64(reader.next(UInt32.self)), active = Double(reader.next(UInt32.self)) / 1000
            let latitude = Double(Int32(bitPattern: reader.next(UInt32.self))) / 1e7
            let longitude = Double(Int32(bitPattern: reader.next(UInt32.self))) / 1e7
            let altitude = Double(bitPattern: reader.next(UInt64.self))
            let speed = Float(bitPattern: reader.next(UInt32.self)), accuracy = Float(bitPattern: reader.next(UInt32.self))
            let stored = Int(reader.next(UInt32.self))
            if !samples.isEmpty, stored != segment { startsSegment = true }
            commit(RoutePoint(timestamp: Date(timeIntervalSince1970: Double(epoch + time) / 1000), latitude: latitude, longitude: longitude,
                              altitude: altitude.isNaN ? nil : altitude, horizontalAccuracy: Double(accuracy), speed: speed.isNaN ? nil : Double(speed)),
                   activeTime: active)
        }
        // A restored recording was interrupted, so what follows is not joined to what came before.
        startsSegment = true
    }

    public func encode(to encoder: any Encoder) throws {
        func milliseconds(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
        let epoch = samples.first.map { milliseconds($0.point.timestamp) } ?? 0
        var data = Data(capacity: samples.count * Self.stride)
        func put(_ value: some FixedWidthInteger) { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
        for sample in samples {
            put(UInt32(clamping: milliseconds(sample.point.timestamp) - epoch))
            put(UInt32(clamping: Int64((sample.activeTime * 1000).rounded())))
            put(Int32(clamping: Int64((sample.point.latitude * 1e7).rounded())))
            put(Int32(clamping: Int64((sample.point.longitude * 1e7).rounded())))
            put((sample.point.altitude ?? .nan).bitPattern)
            put(Float(sample.point.speed ?? .nan).bitPattern)
            put(Float(sample.point.horizontalAccuracy).bitPattern)
            put(UInt32(clamping: sample.segment))
        }
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(limits, forKey: .limits)
        try container.encode(epoch, forKey: .epoch)
        try container.encode(data, forKey: .packed)
    }
}

private struct PackedReader {
    let bytes: [UInt8]
    var offset = 0
    mutating func next<T: FixedWidthInteger & UnsignedInteger>(_ type: T.Type) -> T {
        var value: T = 0
        for index in 0..<MemoryLayout<T>.size { value |= T(bytes[offset + index]) << T(index * 8) }
        offset += MemoryLayout<T>.size
        return value
    }
}
