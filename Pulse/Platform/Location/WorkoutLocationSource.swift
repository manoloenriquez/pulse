import Foundation
import PulseCore

enum WorkoutLocationStatus: Hashable {
    /// Not an outdoor workout, or paused.
    case off
    case searching
    case tracking
    /// Precise location is switched off, so a route would be misleading.
    case approximate
    case denied
    case unavailable
}

enum WorkoutLocationEvent {
    case status(WorkoutLocationStatus)
    case point(RoutePoint)
}

/// Positions for one stretch of an outdoor workout. The source works only while its stream is consumed.
protocol WorkoutLocationSource {
    func events(for activity: ActivityType) -> AsyncStream<WorkoutLocationEvent>
}
