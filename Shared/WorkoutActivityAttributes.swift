import ActivityKit
import Foundation

nonisolated struct WorkoutActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        /// Start of a virtual clock with pauses removed; drives a self-updating timer without pushes.
        var timerStart: Date
        /// Non-nil while paused: the frozen active time in seconds.
        var pausedElapsed: TimeInterval?
        /// `nil` when there is no recent reading, or the user hides health data on the Lock Screen.
        var heartRate: Int?
        var zone: Int?
        /// Preformatted secondary value, for example "3.42 km" or "Set 4 · Bench press".
        var detail: String?
        var restEndsAt: Date?
    }

    var title: String
    var symbolName: String
}
