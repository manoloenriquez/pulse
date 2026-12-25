import Foundation
import PulseCore

/// An invented loop around a public park reservoir, for the demo and for tests. Never touches real GPS.
struct SimulatedLocationSource: WorkoutLocationSource {
    /// Seconds between points.
    var interval: TimeInterval = 1
    var now: () -> Date = { Date() }

    func events(for activity: ActivityType) -> AsyncStream<WorkoutLocationEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: WorkoutLocationEvent.self)
        let task = Task {
            continuation.yield(.status(.searching))
            while !Task.isCancelled {
                continuation.yield(.point(Self.point(at: now(), activity: activity)))
                try? await Task.sleep(for: .seconds(interval))
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }

    /// Position depends on the clock alone, so a session that was interrupted carries on in the right place.
    static func point(at date: Date, activity: ActivityType) -> RoutePoint {
        let speed: Double = switch activity {
        case .cycling: 7.1
        case .walk, .golf: 1.4
        case .hiking: 1.2
        default: 2.85
        }
        let time = date.timeIntervalSince1970.truncatingRemainder(dividingBy: 86_400)
        let angle = (time * speed + 18 * sin(time / 70)) / 395
        let wobble = 1 + 0.10 * sin(3 * angle) + 0.05 * sin(7 * angle)
        return RoutePoint(timestamp: date, latitude: 40.7857 + 0.0031 * wobble * sin(angle), longitude: -73.9632 + 0.0052 * wobble * cos(angle),
                          altitude: 34 + 6 * sin(angle * 2), horizontalAccuracy: 5, speed: speed)
    }
}
