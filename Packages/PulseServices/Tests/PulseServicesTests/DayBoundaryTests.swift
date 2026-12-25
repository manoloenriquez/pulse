import Foundation
import PulseCore
import PulseStore
import Testing
@testable import PulseServices

/// The day of someone who trains after midnight, from raw data to scores.
struct DayBoundaryTests {
    private let zone = TimeZone(identifier: "Asia/Manila")!, band = SourceID("band"), monday = LocalDay("2026-12-21")!

    private func at(_ offset: Int, _ hour: Double) -> Date { (monday + offset).start(in: zone).addingTimeInterval(hour * 3600) }

    private func store() async throws -> PulseDatabase {
        let database = try PulseDatabase.inMemory()
        try await database.recordTimeZone(zone, at: at(-30, 0))
        try await database.setSetting(.profile, UserProfile(birthDate: at(-12_000, 0), manualMaximumHeartRate: 190, manualRestingHeartRate: 50))
        try await database.upsert(source: DataSource(id: band, kind: .healthKit, name: "Band"))
        return database
    }

    private func heart(_ from: Date, _ to: Date, _ bpm: Double) -> [HeartRateSample] {
        stride(from: from.timeIntervalSince1970, to: to.timeIntervalSince1970, by: 60).map {
            HeartRateSample(timestamp: Date(timeIntervalSince1970: $0), bpm: bpm, sourceID: band, origin: .healthKitImport)
        }
    }

    private func sleep(_ from: Date, _ to: Date) -> [SleepSegment] {
        [SleepSegment(externalID: "\(from.timeIntervalSince1970)", stage: .core, start: from, end: to, sourceID: band, timeZoneIdentifier: zone.identifier)]
    }

    @Test func `a workout at half past midnight counts for the evening, and the scores reset after waking up`() async throws {
        let database = try await store()
        func refresh(_ date: Date) async throws { try await RollupCoordinator(database: database, now: { date }).refresh() }
        func today(_ date: Date) async throws -> LocalDay { try await database.dayTimeline().day(for: date) }

        try await database.importSleep(segments: sleep(at(-1, 23), at(0, 7)))
        _ = try await database.insert(heartRate: heart(at(-1, 23), at(0, 7), 52) + heart(at(0, 7), at(1, 0), 75))
        try await refresh(at(1, 0))
        let evening = try #require(try await database.summary(for: monday)?.strain.value?.score)

        // Ten past midnight: nothing has reset.
        #expect(try await today(at(1, 0.2)) == monday)
        _ = try await database.insert(heartRate: heart(at(1, 0.5), at(1, 1.5), 165))
        try await database.save(workout: Workout(activity: .outdoorRun, start: at(1, 0.5), end: at(1, 1.5), timeZoneIdentifier: zone.identifier,
                                                 origin: .tracked, sourceID: band))
        try await refresh(at(1, 1.6))
        let monday1 = try #require(try await database.summary(for: monday))
        #expect(monday1.values[.workoutMinutes] == 60)
        #expect(try #require(monday1.strain.value?.score) > evening + 5)
        #expect(try await database.summary(for: monday + 1) == nil)

        // Asleep from two to nine. The night arrives after waking up.
        _ = try await database.insert(heartRate: heart(at(1, 2), at(1, 9), 50))
        try await refresh(at(1, 8.9))
        try await database.importSleep(segments: sleep(at(1, 2), at(1, 9)))
        try await refresh(at(1, 9.1))
        #expect(try await today(at(1, 9.1)) == monday + 1)
        let monday2 = try #require(try await database.summary(for: monday)), tuesday = try #require(try await database.summary(for: monday + 1))
        #expect(monday2.values[.workoutMinutes] == 60)
        #expect(monday2.sleep.value?.wakeTime == at(0, 7))
        #expect(monday2.computedAt == at(1, 2), "Monday ends when the person falls asleep")
        #expect(tuesday.sleep.value?.wakeTime == at(1, 9))
        #expect(tuesday.values[.workoutMinutes] == nil)
        #expect(try #require(tuesday.strain.value?.score) < 5, "a new day starts from nothing")
        #expect(try await database.dirtyDays().isEmpty)
    }

    @Test func `readings are kept safe before old ones are deleted, also for a night after midnight`() async throws {
        let database = try await store()
        try await database.importSleep(segments: sleep(at(1, 2), at(1, 9)))
        let beats = stride(from: 0.0, to: 7 * 3600, by: 300).map { offset in
            RRRun(start: at(1, 2) + offset, milliseconds: (0..<280).map { $0.isMultiple(of: 2) ? 1040 : 1000 }, sourceID: band, origin: .liveBluetooth)
        }
        try await database.insert(rr: beats)
        let later = at(20, 12)
        try await RollupCoordinator(database: database, now: { later }).refresh()
        let measured = try #require(try await database.summary(for: monday + 1)?.values[.hrvRMSSD])
        #expect(try await database.trimRawData(olderThan: 7, now: later))
        #expect(try await database.rrRuns(in: DateInterval(start: at(1, 0), end: at(2, 0))).isEmpty)
        try await database.markDirty(from: monday)
        try await RollupCoordinator(database: database, now: { later }).refresh()
        #expect(try await database.summary(for: monday + 1)?.values[.hrvRMSSD] == measured)
    }

    @Test func `the demo is not rebuilt at midnight, but once its night is over`() async throws {
        let database = try PulseDatabase.inMemory(), seeder = DemoSeeder(database: database)
        func seed(_ date: Date) async throws -> LocalDay? {
            try await seeder.seedIfNeeded(now: date, timeZone: zone, dayCount: 95)
            return try await database.setting(.demoSeededDay)
        }
        #expect(try await seed(at(0, 20)) == monday)
        try await database.setSetting(.profile, UserProfile(name: "Changed"))
        _ = try await seed(at(1, 0.5))
        #expect(try await database.setting(.profile).name == "Changed")
        #expect(try await seed(at(1, 5)) == monday, "the night is not over")
        try await database.setSetting(.profile, UserProfile(name: "Changed again"))
        #expect(try await seed(at(1, 5.1)) == monday)
        #expect(try await database.setting(.profile).name == "Changed again", "not rebuilt at every launch before that")
        #expect(try await seed(at(1, 11)) == monday + 1)
        #expect(try await database.sleepSessions(endingIn: database.dayTimeline().interval(for: monday + 1)).count >= 1)
    }
}
