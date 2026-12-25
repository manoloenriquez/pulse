import CoreMotion
import PulseCore

/// Steps from the iPhone's own motion sensor. iOS records them all the time and keeps them for seven days, so they are
/// looked up once at the end and nothing has to run during a workout.
nonisolated enum StepCounter {
    struct Result: Sendable, Hashable {
        var steps: Double
        /// Estimated by iOS from the steps and their length.
        var distance: Double?
    }

    static var mayAsk: Bool { CMPedometer.isStepCountingAvailable() && CMPedometer.authorizationStatus() != .denied && CMPedometer.authorizationStatus() != .restricted }
    static var isAllowed: Bool { CMPedometer.isStepCountingAvailable() && CMPedometer.authorizationStatus() == .authorized }

    /// The first call asks for permission. `nil` when any part is unknown, since a partial count would look like a slow workout.
    static func count(in intervals: [DateInterval]) async -> Result? {
        guard mayAsk, !intervals.isEmpty, intervals.allSatisfy({ $0.start > .now - 7 * 86_400 }) else { return nil }
        let pedometer = CMPedometer()
        var total = Result(steps: 0, distance: CMPedometer.isDistanceAvailable() ? 0 : nil)
        for interval in intervals {
            let part: Result? = await withCheckedContinuation { continuation in
                pedometer.queryPedometerData(from: interval.start, to: interval.end) { data, _ in
                    continuation.resume(returning: data.map { Result(steps: $0.numberOfSteps.doubleValue, distance: $0.distance?.doubleValue) })
                }
            }
            guard let part else { return nil }
            total.steps += part.steps
            total.distance = part.distance.flatMap { new in total.distance.map { $0 + new } }
        }
        return total.steps > 0 ? total : nil
    }
}

nonisolated extension Workout {
    /// The time without pauses.
    var activeIntervals: [DateInterval] {
        var result: [DateInterval] = [], from = start
        for pause in pauses.sorted(by: { $0.start < $1.start }) {
            if pause.start > from { result.append(DateInterval(start: from, end: pause.start)) }
            from = max(from, pause.end)
        }
        if end > from { result.append(DateInterval(start: from, end: end)) }
        return result
    }

    mutating func add(_ result: StepCounter.Result) {
        self[.steps] = result.steps
        if activity.profile.metrics.contains(.averageCadence), activeDuration >= 60 { self[.averageCadence] = result.steps / (activeDuration / 60) }
    }
}
