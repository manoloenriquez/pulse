import CryptoKit
import Foundation
import PulseCore
import PulseStore

public extension PulseDatabase {
    /// Notes where the user is now. Writes only when the zone is new, so ordinary launches change nothing.
    func noteTimeZone(_ zone: TimeZone, at date: Date) async throws {
        let timeline = try await timeZoneTimeline()
        // An empty log falls back to the current zone, starting in the distant past.
        let isRecorded = timeline.changes.first?.from != .distantPast
        guard !isRecorded || timeline.timeZone(at: date).identifier != zone.identifier else { return }
        try await recordTimeZone(zone, at: date)
    }

    /// Deletes raw readings older than `days` without losing what was learned from them.
    ///
    /// Heart rate survives as minute averages. Nightly HRV would not survive, because it can only be
    /// calculated from heartbeat intervals, so each night's result is first saved as a value of its own.
    func trimRawData(olderThan days: Int, now: Date) async throws {
        let timeline = try await timeZoneTimeline()
        let last = timeline.day(for: now) - days
        guard let first = try await firstRecordedDay(), first <= last else { return }
        // What a day still waiting for its calculation would yield is not known yet. The next time is soon enough.
        guard try await !dirtyDays().contains(where: { $0.day <= last + 1 }) else { return }
        var kept: [QuantitySample] = []
        // One day more: a night that began before the limit belongs to the morning after it.
        for summary in try await summaries(in: DayRange(first, last + 1)) {
            try Task.checkCancellation()
            let interval = timeline.interval(for: summary.day)
            let moment = summary.sleep.value?.wakeTime ?? interval.start.addingTimeInterval(interval.duration / 4)
            let nightSpan = DateInterval(start: interval.start.addingTimeInterval(-12 * 3600), end: interval.end)
            for (metric, kind) in [(MetricID.hrvRMSSD, QuantityKind.hrvRMSSD), (.hrvSDNN, .hrvSDNN)] {
                for (source, value) in summary.sourceValues[metric] ?? [:] {
                    guard try await !rrRuns(in: nightSpan, source: source).isEmpty else { continue }
                    kept.append(QuantitySample(id: Self.stableID("\(kind.rawValue)|\(source)|\(summary.day)"), kind: kind, start: moment,
                                               value: value, sourceID: source, origin: .derived, context: .overnight))
                }
            }
        }
        try Task.checkCancellation()
        try await applyRetention(rawHeartRateDays: days, rawRRDays: days, keeping: kept, now: now)
    }

    /// The same input always gives the same ID, so running twice replaces instead of duplicating.
    private static func stableID(_ text: String) -> UUID {
        let bytes = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}
