import Foundation
import PulseCore
import PulseMetrics
import Testing
@testable import PulseServices

@Suite struct SleepSuggestionTests {
    @Test func `proposed nights are close to the simulated ones`() async throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let zone = try #require(TimeZone(identifier: "Europe/Paris"))
        let physiology = DemoPhysiology(now: now, homeTimeZone: zone, dayCount: 30)
        var errors: [Double] = [], nights = 0
        var previous: [HeartRateSample] = []
        try await physiology.forEachDay { _, day in
            defer { previous = day.heartRate }
            guard let night = day.sleep.first(where: { !$0.isNap }) else { return }
            nights += 1
            let samples = (previous + day.heartRate).filter {
                $0.timestamp > night.end.addingTimeInterval(-15 * 3600) && $0.timestamp < night.end.addingTimeInterval(3 * 3600)
            }
            let minutes = Dictionary(grouping: samples) { Int($0.timestamp.timeIntervalSince1970 / 60) }
            let buckets = minutes.keys.sorted().map { key -> HeartRateBucket in
                let rates = (minutes[key] ?? []).map(\.bpm)
                return HeartRateBucket(start: Date(timeIntervalSince1970: Double(key) * 60), duration: 60,
                                       average: rates.reduce(0, +) / Double(rates.count), minimum: rates.min() ?? 0,
                                       maximum: rates.max() ?? 0, count: rates.count, sourceID: SourceID("s"))
            }
            guard let guess = SleepSuggestion.night(buckets: buckets, restingHeartRate: nil) else { return }
            errors += [abs(guess.start.timeIntervalSince(night.start)) / 60, abs(guess.end.timeIntervalSince(night.end)) / 60]
        }
        #expect(errors.count >= nights * 2 * 8 / 10, "\(errors.count / 2) of \(nights)")
        let median = errors.sorted()[errors.count / 2]
        #expect(median < 30, "median error \(median) minutes")
    }

    @Test func `a restless or short recording proposes nothing`() {
        func bucket(_ minute: Int, _ bpm: Double) -> HeartRateBucket {
            HeartRateBucket(start: Date(timeIntervalSince1970: Double(minute) * 60), duration: 60, average: bpm, minimum: bpm, maximum: bpm,
                            count: 60, sourceID: SourceID("s"))
        }
        #expect(SleepSuggestion.night(buckets: (0..<100).map { bucket($0, 50) }, restingHeartRate: 50) == nil)
        // Awake all night at 80 with a known resting rate of 52.
        #expect(SleepSuggestion.night(buckets: (0..<600).map { bucket($0, 80) }, restingHeartRate: 52) == nil)
    }
}
