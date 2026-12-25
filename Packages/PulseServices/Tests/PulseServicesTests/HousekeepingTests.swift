import Foundation
import PulseCore
import PulseStore
import Testing
@testable import PulseServices

@Suite struct HousekeepingTests {
    @Test func `trimming raw data keeps every nightly HRV value`() async throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let zone = try #require(TimeZone(identifier: "Europe/Paris"))
        let database = try PulseDatabase.inMemory()
        try await DemoSeeder(database: database).seedIfNeeded(now: now, timeZone: zone, dayCount: 24)
        let rollup = RollupCoordinator(database: database, now: { now })
        try await rollup.refresh()
        let today = LocalDay(now, in: zone)
        let range = DayRange(endingAt: today, count: 24)
        let before = try await database.dailyValues(metrics: [.hrvRMSSD], in: range)[.hrvRMSSD] ?? [:]
        #expect(before.count > 10)

        try await database.trimRawData(olderThan: 5, now: now)
        try await database.markDirty(from: range.first)
        try await rollup.refresh()

        let after = try await database.dailyValues(metrics: [.hrvRMSSD], in: range)[.hrvRMSSD] ?? [:]
        #expect(Set(after.keys) == Set(before.keys))
        for (day, value) in before { #expect(abs((after[day] ?? 0) - value) < 0.01, "\(day) \(today - day) days ago: \(value) became \(String(describing: after[day]))") }
        let old = try await database.rrRuns(in: DateInterval(start: now.addingTimeInterval(-30 * 86_400), end: now.addingTimeInterval(-7 * 86_400)))
        #expect(old.isEmpty)
    }

    @Test func `the time zone is logged once and again only after travel`() async throws {
        let database = try PulseDatabase.inMemory()
        let start = Date(timeIntervalSince1970: 1_780_000_000)
        let paris = try #require(TimeZone(identifier: "Europe/Paris")), tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
        for hour in 0..<3 { try await database.noteTimeZone(paris, at: start.addingTimeInterval(Double(hour) * 3600)) }
        try await database.noteTimeZone(tokyo, at: start.addingTimeInterval(86_400))
        #expect(try await database.timeZoneTimeline().changes.map(\.timeZoneIdentifier) == ["Europe/Paris", "Asia/Tokyo"])
    }

    /// A change reaches the 60 days after it. Closing the app halfway must not leave some of them out of date for good.
    @Test func `an interrupted recalculation is completed later`() async throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000)
        let database = try PulseDatabase.inMemory()
        try await database.recordTimeZone(.gmt, at: .distantPast)
        let changed = LocalDay(now, in: .gmt) - 20
        try await database.upsert(source: .manual)
        _ = try await database.insert(heartRate: [HeartRateSample(timestamp: changed.start(in: .gmt).addingTimeInterval(3600), bpm: 60, sourceID: .manual, origin: .liveBluetooth)])
        await #expect(throws: CancellationError.self) {
            try await RollupCoordinator(database: database, now: { now }).refresh { fraction in
                if fraction > 0.3 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        let left = try await database.dirtyDays()
        #expect((5..<20).contains(left.count))
        #expect(left.allSatisfy { $0.isDependent && $0.day > changed })
        try await Task { try await RollupCoordinator(database: database, now: { now }).refresh() }.value
        #expect(try await database.dirtyDays().isEmpty)
        #expect(try await database.summaries(in: DayRange(changed, changed + 20)).count == 21)
    }
}
