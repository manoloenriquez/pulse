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
}
