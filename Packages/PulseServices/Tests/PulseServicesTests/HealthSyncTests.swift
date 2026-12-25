import Foundation
import PulseCore
import PulseStore
import Testing
@testable import PulseServices

struct HealthSyncTests {
    @Test func pagingResumesAfterFailureAndDoesNotBlockOtherTypes() async throws {
        let db = try PulseDatabase.inMemory()
        let hr = HealthRecordType.quantity(.heartRate)
        let source = HealthFixture([hr, .quantity(.height)])
        let first = record(.quantity(68))
        let second = record(.quantity(72))
        await source.enqueue(hr, [first, record(.quantity(99), source: HealthSource(bundle: "app.pulse", name: "Pulse"))],
                             more: true)
        await source.enqueue(hr, [second])
        await source.enqueue(.quantity(.height), [record(.quantity(1.7))])
        await source.failOnce(hr, at: 1)
        let failed = await HealthSyncEngine(database: db, source: source).sync()
        #expect(failed.failed == [hr])
        #expect(failed.records[hr] == 1)
        #expect(try await db.latestHeartRate()?.bpm == 68)
        #expect(try await db.quantities(kind: .height, in: healthWindow).first?.value == 1.7)

        let engine = HealthSyncEngine(database: db, source: source)
        let resumed = await engine.sync()
        #expect(resumed.failed.isEmpty)
        #expect(await source.requests[hr] == [0, 1, 1])
        await source.enqueue(hr, [second])
        _ = await engine.sync()
        let unchanged = await engine.sync()
        #expect(unchanged.hasReceivedData && unchanged.total == 0)
        #expect(try await db.heartRateMinutes(in: healthWindow).first?.count == 2)
        await source.enqueue(hr, deleted: [first.id])
        _ = await engine.sync()
        #expect(try await db.heartRateMinutes(in: healthWindow).first?.average == 72)
    }

    @Test func preservesSourcesAndDistinctHRVMethods() async throws {
        let db = try PulseDatabase.inMemory()
        let source = HealthFixture([.quantity(.hrvRMSSD), .quantity(.hrvSDNN)])
        let garmin = HealthSource(bundle: "com.garmin.connect.mobile", name: "Connect", product: "iPhone")
        let whoop = HealthSource(bundle: "com.whoop.iphone", name: "WHOOP")
        #expect(watch.dataSource.kind == .appleWatch)
        #expect(garmin.dataSource.kind == .garmin)
        #expect(whoop.dataSource.kind == .whoop)
        #expect(HealthSource(bundle: "other", name: "Other").dataSource.kind == .healthKit)
        await source.enqueue(.quantity(.hrvRMSSD), [record(.quantity(42), source: whoop)])
        await source.enqueue(.quantity(.hrvSDNN), [record(.quantity(30), source: garmin)])
        _ = await HealthSyncEngine(database: db, source: source).sync()
        let sdnn = try await db.quantities(kind: .hrvSDNN, in: healthWindow)
        #expect(sdnn.map(\.value) == [30])
        #expect(sdnn.first?.sourceID == .healthKit(bundle: garmin.bundle, product: "iPhone"))
        #expect(try await db.quantities(kind: .hrvRMSSD, in: healthWindow).map(\.value) == [42])
    }

    @Test func rawSleepAcrossMidnightUsesMetadataAndTimeline() async throws {
        let db = try PulseDatabase.inMemory()
        try await db.recordTimeZone(.gmt, at: healthDate)
        let source = HealthFixture([.sleep])
        let bed = record(.sleep(.inBed), start: healthDate.addingTimeInterval(-3600), duration: 7200)
        let core = record(.sleep(.core), start: healthDate.addingTimeInterval(-1800), duration: 3600)
        let nap = record(.sleep(.deep), start: healthDate.addingTimeInterval(36_000), duration: 2400, zone: "Asia/Manila")
        await source.enqueue(.sleep, [bed, core, nap])
        let engine = HealthSyncEngine(database: db, source: source)
        _ = await engine.sync()
        let sessions = try await db.sleepSessions(in: healthWindow)
        #expect(sessions.count == 2)
        #expect(sessions.first?.hasInBedTimes == true)
        #expect(sessions.first?.timeZoneIdentifier == TimeZone.gmt.identifier)
        #expect(sessions.first?.asleepDuration == 3600)
        #expect(sessions.last?.timeZoneIdentifier == "Asia/Manila")
        await source.enqueue(.sleep, deleted: [bed.id])
        _ = await engine.sync()
        #expect(try await db.sleepSessions(in: healthWindow).first?.start == core.start)
    }

    @Test func heartbeatGapsSplitAndDeleteTogether() async throws {
        let db = try PulseDatabase.inMemory()
        let source = HealthFixture([.heartbeatSeries])
        let series = record(.beats([0.2, 1, 2, 10, 11, 11.75].map { Heartbeat(offset: $0, precededByGap: $0 == 10) }))
        await source.enqueue(.heartbeatSeries, [series])
        _ = await HealthSyncEngine(database: db, source: source).sync()
        let runs = try await db.rrRuns(in: healthWindow)
        #expect(runs.map(\.milliseconds) == [[800, 1000], [1000, 750]])
        #expect(Set(runs.map(\.recordingID)).count == 2)
        #expect(runs.last?.start == healthDate.addingTimeInterval(10))
        await source.enqueue(.heartbeatSeries, deleted: [series.id])
        _ = await HealthSyncEngine(database: db, source: source).sync()
        #expect(try await db.rrRuns(in: healthWindow).isEmpty)
    }

    @Test(arguments: [("2025-03-09", 23), ("2025-11-02", 25)])
    func cumulativeTotalsAndDeletionAcrossDST(date: String, hours: Int) async throws {
        let db = try PulseDatabase.inMemory()
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        try await db.recordTimeZone(zone, at: healthDate)
        let day = try #require(LocalDay(date))
        let interval = TimeZoneTimeline(timeZone: zone).interval(for: day)
        let source = HealthFixture([.quantity(.steps)])
        let sample = record(.quantity(9999), start: interval.start)
        await source.enqueue(.quantity(.steps), [sample])
        let buckets = Dictionary(uniqueKeysWithValues: (0..<hours).map {
            (interval.start.addingTimeInterval(Double($0) * 3600), 2.0)
        })
        await source.setSums(buckets, failOnce: true)
        let now = interval.end.addingTimeInterval(30 * 86400)
        let failed = await HealthSyncEngine(database: db, source: source, now: { now }).sync()
        #expect(failed.failed == [.quantity(.steps)])
        let engine = HealthSyncEngine(database: db, source: source, now: { now })
        _ = await engine.sync()
        let totals = try await db.resolvedDailyBySource(kind: .steps, in: interval)
        #expect(totals == [.healthKitMerged: Double(hours * 2)])
        #expect(await source.windows.first?.start == interval.start)
        #expect(try await db.quantities(kind: .steps, in: interval).count == hours)
        await source.enqueue(.quantity(.steps), deleted: [sample.id])
        await source.setSums([:])
        _ = await engine.sync()
        #expect(await source.windows.contains { $0.contains(interval.start) })
        #expect(try await db.quantities(kind: .steps, in: interval).isEmpty)
    }

    @Test func backgroundBudgetAndOwnCumulativeSamples() async throws {
        let db = try PulseDatabase.inMemory()
        try await db.recordTimeZone(.gmt, at: healthDate)
        let type = HealthRecordType.quantity(.activeEnergy)
        let source = HealthFixture([type])
        let engine = HealthSyncEngine(database: db, source: source, now: { healthDate })
        await source.enqueue(type, [record(.quantity(100), source: HealthSource(bundle: "app.pulse", name: "Pulse"))])
        let expired = await engine.sync(budget: .zero)
        #expect(expired.interrupted && expired.failed.isEmpty)
        #expect(await source.requests.isEmpty)
        let own = await engine.sync()
        #expect(!own.hasReceivedData && own.total == 0)
        #expect(await source.windows.isEmpty)
        await source.enqueue(type, [record(.quantity(900))])
        await source.setSums([healthDate: 20])
        _ = await engine.sync()
        #expect(await source.windows == [DateInterval(start: healthDate.addingTimeInterval(-6 * 86_400),
                                                       duration: 7 * 86_400)])
        #expect(try await db.quantities(kind: .activeEnergy, in: healthWindow).map(\.value) == [20])
    }

    @Test(.timeLimit(.minutes(1))) func concurrentRequestsShareOneFollowUp() async throws {
        let source = HealthFixture([.sleep])
        await source.hold()
        let engine = HealthSyncEngine(database: try .inMemory(), source: source)
        async let first = engine.sync()
        while await source.requests.isEmpty { try Task.checkCancellation(); await Task.yield() }
        async let second = engine.sync()
        async let third = engine.sync()
        while await engine.pendingRequests < 2 { try Task.checkCancellation(); await Task.yield() }
        await source.release()
        _ = await (first, second, third)
        #expect(await source.requests[.sleep]?.count == 2)
    }
}
