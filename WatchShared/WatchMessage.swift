import Foundation
import PulseCore

/// What the iPhone and the watch tell each other during a workout, over the link Apple Health keeps between them.
/// Start, pause, continue and end are not among them: those belong to the shared workout session itself.
nonisolated enum WatchMessage: Codable, Sendable, Hashable {
    struct Reading: Codable, Sendable, Hashable {
        var date: Date
        var bpm: Double
    }

    // From the watch.
    case recording(ActivityType, start: Date)
    case readings([Reading])
    /// The watch saved the workout to Apple Health. A locked watch does not tell under which identifier.
    case saved(UUID?)
    case notSaved

    // From the iPhone.
    /// The iPhone keeps the record of this workout. The watch measures and shows it.
    case joined(ActivityType)
    case discard

    var data: Data? { try? JSONEncoder().encode(self) }
    init?(_ data: Data) {
        guard let value = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        self = value
    }
}
