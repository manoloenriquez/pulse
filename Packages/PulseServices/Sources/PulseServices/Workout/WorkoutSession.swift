import Foundation
import PulseCore

/// One workout while it happens.
///
/// A pure value without a clock: every event brings its own date, so the same events always give the same result
/// and a session read back from disk continues exactly where it stopped.
public struct WorkoutSession: Sendable, Hashable, Codable, Identifiable {
    public enum Phase: String, Sendable, Hashable, Codable { case running, paused, finished, discarded }

    /// A session without any sign of life for this long is not continued without asking.
    public static let staleAfter: TimeInterval = 6 * 3600

    public let id: UUID
    public let activity: ActivityType
    public var title: String?
    public let start: Date
    public let timeZoneIdentifier: String
    public private(set) var phase = Phase.running
    /// Completed pauses, ascending and never overlapping.
    public private(set) var pauses: [DateInterval] = []
    public private(set) var pausedAt: Date?
    public private(set) var end: Date?
    /// The last event, or the last moment the app is known to have been recording.
    public private(set) var lastActivity: Date
    public private(set) var track: RouteTrack
    public private(set) var strength: StrengthLog
    public private(set) var rest: RestTimer?
    /// Template the session was started from.
    public let templateID: UUID?

    public init(id: UUID = UUID(), activity: ActivityType, title: String? = nil, start: Date, timeZoneIdentifier: String,
                strength: StrengthLog = StrengthLog(), templateID: UUID? = nil) {
        self.id = id
        self.activity = activity
        self.title = title
        self.start = start
        self.timeZoneIdentifier = timeZoneIdentifier
        self.strength = strength
        self.templateID = templateID
        lastActivity = start
        track = RouteTrack(activity: activity)
    }

    public var isPaused: Bool { phase == .paused }
    public var isRunning: Bool { phase == .running }
    public var displayTitle: String { title.flatMap { $0.isEmpty ? nil : $0 } ?? activity.title }

    // MARK: Time

    /// Time since the start, pauses included.
    public func elapsed(at date: Date) -> TimeInterval { max(0, (end ?? date).timeIntervalSince(start)) }

    /// Time spent working out.
    public func activeTime(at date: Date) -> TimeInterval {
        let limit = end ?? pausedAt ?? date
        return max(0, limit.timeIntervalSince(start) - pauses.reduce(0) { $0 + max(0, min($1.end, limit).timeIntervalSince($1.start)) })
    }

    /// Start of a clock that never paused and shows the same active time. Constant while running.
    public var timerStart: Date { start.addingTimeInterval(pauses.reduce(0) { $0 + $1.duration }) }

    public func isStale(at date: Date) -> Bool { date.timeIntervalSince(lastActivity) > Self.staleAfter }

    // MARK: Events

    public mutating func pause(at date: Date) {
        guard phase == .running else { return }
        pausedAt = max(date, pauses.last?.end ?? start)
        phase = .paused
        track.breakSegment()
        note(date)
    }

    public mutating func resume(at date: Date) {
        guard phase == .paused, let from = pausedAt else { return }
        if date > from { pauses.append(DateInterval(start: from, end: date)) }
        pausedAt = nil
        phase = .running
        note(date)
    }

    /// Ends the workout. Finishing while paused ends it where the pause began.
    public mutating func finish(at date: Date) {
        guard phase == .running || phase == .paused else { return }
        end = max(pausedAt ?? date, pauses.last?.end ?? start)
        pausedAt = nil
        rest = nil
        phase = .finished
    }

    public mutating func discard() {
        phase = .discarded
        rest = nil
    }

    /// Records that the app was alive and recording.
    public mutating func note(_ date: Date) { lastActivity = max(lastActivity, date) }

    /// Ignored while paused and for points from before the start, such as a cached position.
    @discardableResult
    public mutating func add(_ point: RoutePoint) -> RouteTrack.Outcome? {
        guard phase == .running, point.timestamp >= max(start, pauses.last?.end ?? start) else { return nil }
        let outcome = track.add(point, activeTime: activeTime(at: point.timestamp))
        if outcome == .added { note(point.timestamp) }
        return outcome
    }

    // MARK: Strength

    public mutating func editStrength(at date: Date, _ change: (inout StrengthLog) -> Void) {
        change(&strength)
        note(date)
    }

    /// Completes a set and starts the rest that follows it.
    public mutating func completeSet(_ id: UUID, at date: Date) {
        let seconds = strength.complete(id, at: date)
        rest = seconds.flatMap { $0 > 0 ? RestTimer(start: date, end: date.addingTimeInterval(TimeInterval($0))) : nil }
        note(date)
    }

    public mutating func reopenSet(_ id: UUID, at date: Date) {
        strength.reopen(id)
        rest = nil
        note(date)
    }

    public mutating func startRest(seconds: TimeInterval, at date: Date) {
        rest = seconds > 0 ? RestTimer(start: date, end: date.addingTimeInterval(seconds)) : nil
        note(date)
    }

    public mutating func adjustRest(by seconds: TimeInterval, at date: Date) {
        guard var timer = rest else { return }
        timer.end = timer.end.addingTimeInterval(seconds)
        rest = timer.end > date ? timer : nil
        note(date)
    }

    public mutating func endRest() { rest = nil }

    // MARK: Result

    /// The record to store. `nil` until the workout is finished.
    public func workout(sourceID: SourceID) -> Workout? {
        guard phase == .finished, let end else { return nil }
        var workout = Workout(id: id, activity: activity, title: title, start: start, end: end, timeZoneIdentifier: timeZoneIdentifier,
                              pauses: pauses, origin: .tracked, sourceID: sourceID)
        if track.distance > 0 {
            workout.distanceMeters = track.distance
            workout.elevationGainMeters = track.hasAltitude ? track.elevationGain : nil
        }
        return workout
    }

    public var exerciseSets: [ExerciseSet] { strength.exerciseSets(workoutID: id) }
}

/// Rest as an end date, so it needs no ticking and stays right after the app was suspended.
public struct RestTimer: Sendable, Hashable, Codable {
    public let start: Date
    public internal(set) var end: Date
    public var total: TimeInterval { max(0, end.timeIntervalSince(start)) }
    public func remaining(at date: Date) -> TimeInterval { max(0, end.timeIntervalSince(date)) }
}

/// The saved form of a running session.
public struct StoredWorkoutSession: Sendable, Codable {
    static let currentVersion = 1
    var version = Self.currentVersion
    public var session: WorkoutSession

    public init(_ session: WorkoutSession) { self.session = session }

    public func encoded() throws -> Data {
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        return try encoder.encode(self)
    }

    public init(data: Data) throws {
        let stored = try PropertyListDecoder().decode(Self.self, from: data)
        guard stored.version <= Self.currentVersion else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "Saved by a newer version"))
        }
        self = stored
    }
}
