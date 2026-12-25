import ActivityKit
import Foundation

nonisolated struct WorkoutActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable, Sendable {
        /// Start of a virtual clock with pauses removed; drives a self-updating timer without pushes.
        var timerStart: Date
        /// Non-nil while paused: the frozen active time in seconds.
        var pausedElapsed: TimeInterval?
        /// `nil` when there is no recent reading, or the user hides health data on the Lock Screen.
        /// Views also drop it once the activity is stale, so an old reading never looks current.
        var heartRate: Int?
        var zone: Int?
        /// Preformatted secondary value, for example "3.42 km" or "Set 4 of 12, Bench Press".
        /// `nil` as well when the user hides values on the Lock Screen.
        var detail: String?
        var restStartedAt: Date?
        var restEndsAt: Date?

        /// The span of a rest that has not run out yet.
        func rest(at date: Date) -> ClosedRange<Date>? {
            guard let end = restEndsAt, end > date else { return nil }
            return min(restStartedAt ?? date, end)...end
        }
    }

    var title: String
    var symbolName: String
}
