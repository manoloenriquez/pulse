import Foundation
import PulseCore

/// What the iPhone and the watch tell each other during a workout, over the link Apple Health keeps between them.
/// Pause, continue and end are not among them: those belong to the shared workout session itself.
nonisolated enum WatchMessage: Codable, Sendable, Hashable {
    struct Reading: Codable, Sendable, Hashable {
        var date: Date
        var bpm: Double
    }

    /// The workout on the watch. Sent whenever a link opens, also again after a lost one.
    struct Status: Codable, Sendable, Hashable {
        var activity: ActivityType
        var start: Date
        /// Seconds without pauses, at `date`.
        var elapsed: TimeInterval
        var date = Date.now
        var isPaused = false
        /// The iPhone asked for it. Otherwise it was started on the watch.
        var isRequested = false
        /// The iPhone's workout that this one belongs to, once the iPhone has said so.
        var workoutID: UUID?
    }

    // From the watch.
    case recording(Status)
    case readings([Reading])
    /// The watch saved the workout to Apple Health. A locked watch does not tell under which identifier.
    case saved(UUID?, workoutID: UUID?)
    case notSaved(workoutID: UUID?)

    // From the iPhone.
    /// The iPhone keeps the record of this workout under this identifier. The watch measures and shows it.
    case joined(ActivityType, workoutID: UUID)
    case discard

    var data: Data? { try? JSONEncoder().encode(self) }
    init?(_ data: Data) {
        guard let value = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = value
    }
}
