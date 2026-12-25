import Foundation
import PulseCore

/// Proposes when a night may have started and ended, from heart rate alone, for the user to confirm.
///
/// This is a convenience for people whose sensor records heart rate but no sleep. The proposal is never
/// stored or scored by itself: lying still while awake looks the same to a heart rate sensor.
public enum SleepSuggestion {
    /// - Parameters:
    ///   - buckets: Resolved minute averages covering the night, ascending.
    ///   - restingHeartRate: The user's usual resting rate, if known.
    /// - Returns: The longest calm stretch of at least three hours, or `nil`.
    public static func night(buckets: [HeartRateBucket], restingHeartRate: Double?) -> DateInterval? {
        let usable = buckets.filter(\.usable)
        guard usable.count >= 180 else { return nil }
        let smooth = usable.indices.map { index -> Double in
            // Eleven minutes, but only neighbours that really are close in time.
            let near = usable[max(0, index - 5)...min(usable.count - 1, index + 5)]
                .filter { abs($0.start.timeIntervalSince(usable[index].start)) <= 330 }.map(\.average)
            return Statistics.median(near) ?? usable[index].average
        }
        let sorted = smooth.sorted()
        let floor = sorted[sorted.count / 10]
        // A resting rate from other nights guards against a window that is calm throughout, such as an evening on the sofa.
        let reference = min(floor, restingHeartRate ?? floor)
        let limit = reference * 1.17

        var best: DateInterval?
        var start: Date?, lastCalm: Date?, calm = 0, total = 0
        func close() {
            defer { start = nil; lastCalm = nil; calm = 0; total = 0 }
            guard let start, let lastCalm, total > 0, Double(calm) / Double(total) >= 0.75 else { return }
            let span = DateInterval(start: start, end: max(start, lastCalm))
            if span.duration >= 3 * 3600, span.duration > (best?.duration ?? 0) { best = span }
        }
        for (bucket, rate) in zip(usable, smooth) {
            // More than 25 restless or unrecorded minutes in a row end the stretch.
            if let last = lastCalm, bucket.start.timeIntervalSince(last) > 1500 { close() }
            if start != nil { total += 1 }
            guard rate <= limit else { continue }
            if start == nil { start = bucket.start; total = 1 }
            calm += 1
            lastCalm = bucket.end
        }
        close()
        return best
    }
}
