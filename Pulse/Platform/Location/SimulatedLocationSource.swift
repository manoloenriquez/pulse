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
        if activity.profile.isDownhill { return slope(at: date) }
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

    /// Up with the lift, a short stop, and down in turns, again and again.
    private static func slope(at date: Date) -> RoutePoint {
        func place(_ time: Double) -> (north: Double, east: Double, altitude: Double) {
            let lift = 420.0, stop = 60.0, run = 240.0
            let time = time.truncatingRemainder(dividingBy: lift + stop + run)
            let height = time < lift ? time / lift : time < lift + stop ? 1 : 1 - (time - lift - stop) / run
            let turns = time < lift + stop ? 0 : 60 * sin(height * 12 * .pi) * min(1, 8 * height, 8 * (1 - height))
            return (1_300 * height, turns, 2_100 + 340 * height)
        }
        let time = date.timeIntervalSince1970.truncatingRemainder(dividingBy: 86_400)
        let here = place(time), before = place(max(0, time - 1))
        return RoutePoint(timestamp: date, latitude: 46.0 + here.north / 111_195, longitude: 7.75 + here.east / 77_200, altitude: here.altitude,
                          horizontalAccuracy: 5, speed: hypot(here.north - before.north, here.east - before.east))
    }
}
