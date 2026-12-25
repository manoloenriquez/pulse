import Foundation
import GRDB
import PulseCore
import Testing

@testable import PulseStore

let epoch = Date(timeIntervalSince1970: 1_700_006_400)
let window = DateInterval(start: epoch, duration: 86400)
func sample(
    _ seconds: Double = 0, _ bpm: Double = 70, _ source: SourceID = .manual,
    _ id: String? = nil, _ quality: SampleQuality = .good
) -> HeartRateSample {
    .init(
        timestamp: epoch.addingTimeInterval(seconds), bpm: bpm, sourceID: source, quality: quality, origin: .manualEntry,
        externalID: id)
}

@Test func duplicateAndRebuild() async throws {
    let store = try PulseDatabase.inMemory()
    let result = try await store.insert(heartRate: [
        sample(), sample(), sample(0, 90, .manual, "a"), sample(1, 120, .manual, "b", .suspect),
    ])
    #expect(result.inserted == 3 && result.duplicates == 1)
    #expect(try await store.heartRateMinutes(in: window).first?.average == 80)
    #expect(try await store.latestHeartRate()?.quality == .suspect)
    try await store.deleteSamples(externalIDs: ["a"])
    let minute = try #require(try await store.heartRateMinutes(in: window).first)
    #expect(minute.count == 1 && minute.maximum == 70 && minute.minimum == 70)
}

@Test func resolution() async throws {
    let db = try PulseDatabase.inMemory()
    let watch = SourceID("watch")
    try await db.upsert(source: .init(id: watch, kind: .appleWatch, name: "Watch"))
    try await db.insert(heartRate: [sample(), sample(1, 90), sample(2, 160, watch), sample(61, 110, watch)])
    let minutes = try await db.heartRateMinutes(in: window, priority: .init())
    #expect(minutes.map(\.average) == [80, 110])
    #expect(try await db.heartRateMinutes(in: window, priority: .init(), singleSource: true).map(\.average) == [160, 110])
    let bucket = try #require(try await db.heartRateBuckets(in: window, bucket: 3600, priority: .init()).first)
    #expect(bucket.count == 3 && bucket.average == 90 && bucket.sourceID == .derived)
    #expect(try await db.heartRateMinutes(in: window, priority: .init(disabled: [.manual])).first?.average == 160)
}

@Test func quantitiesByContext() async throws {
    let db = try PulseDatabase.inMemory()
    func q(_ value: Double, _ context: MeasurementContext, _ quality: SampleQuality = .good) -> QuantitySample {
        .init(
            kind: .hrvRMSSD, start: epoch, value: value, sourceID: .manual, quality: quality, origin: .manualEntry,
            context: context)
    }
    try await db.upsert(quantities: [
        q(99, .morning), q(13, .unspecified), q(17, .overnight), q(70, .overnight, .suspect), q(-1, .overnight),
    ])
    #expect(try await db.resolvedDaily(kind: .hrvRMSSD, in: window, priority: .init())?.value == 15)
    #expect(try await db.resolvedDaily(kind: .hrvRMSSD, in: window, priority: .init(), context: .morning)?.value == 99)
    #expect(try await db.resolvedDailyBySource(kind: .hrvRMSSD, in: window) == [.manual: 15])
    #expect(try await db.lastSampleDates()[.manual] == epoch)
    try await db.replaceQuantities(kind: .hrvRMSSD, source: .manual, in: window, with: [])
    #expect(try await db.quantities(kind: .hrvRMSSD, in: window).isEmpty)
}

@Test func rrExactnessAndRetention() async throws {
    let db = try PulseDatabase.inMemory()
    let values = (600...1200).map { Float($0) * 1000 / 1024 }
    let run = RRRun(start: epoch, milliseconds: values, sourceID: .manual, origin: .liveBluetooth)
    try await db.insert(rr: run)
    try await db.insert(heartRate: [sample()])
    #expect(try await db.rrRuns(in: window, source: .manual) == [run])
    let data = try await db.writer.read { try Data.fetchOne($0, sql: "SELECT intervals FROM rr_run") }
    #expect(data == values.map { $0.bitPattern.littleEndian }.withUnsafeBytes { Data($0) })
    // A day that still waits for its calculation keeps its readings.
    #expect(try await db.trimRawData(olderThan: 1, now: Date()) == false)
    #expect(try await db.rrRuns(in: window) == [run])
    for entry in try await db.dirtyDays() {
        try await db.commit(summary: DailySummary(day: entry.day), generation: entry.generation)
    }
    #expect(try await db.trimRawData(olderThan: 1, now: Date()))
    #expect(try await db.latestHeartRate() == nil)
    #expect(try await db.rrRuns(in: window).isEmpty)
    #expect(try await db.heartRateMinutes(in: window).count == 1)
}

@Test func importRollbackAndReplay() async throws {
    let db = try PulseDatabase.inMemory()
    let batch = ImportBatch(
        key: "hk", anchor: Data([1]), heartRate: [sample(0, 70, .manual, "old")],
        quantities: [
            .init(kind: .steps, start: epoch, value: 8, sourceID: .manual, origin: .manualEntry, externalID: "steps")
        ])
    try await db.commitImport(batch)
    try await db.commitImport(batch)
    let before = try await db.dirtyDays()
    let invalid = ImportBatch(
        key: "hk", anchor: Data([2]), heartRate: [sample(1)],
        segments: [
            .init(externalID: "bad", stage: .rem, start: epoch, end: epoch, sourceID: .manual, timeZoneIdentifier: "UTC")
        ], deletedExternalIDs: ["old", "steps"])
    await #expect(throws: (any Error).self) { try await db.commitImport(invalid) }
    #expect(try await db.checkpoint("hk") == Data([1]))
    #expect(try await db.latestHeartRate()?.externalID == "old")
    #expect(try await db.heartRateMinutes(in: window).first?.count == 1)
    #expect(try await db.quantities(kind: .steps, in: window).count == 1)
    #expect(try await db.dirtyDays() == before)
}

@Test func dirtyRaceAndChart() async throws {
    let db = try PulseDatabase.inMemory()
    try await db.insert(heartRate: [sample()])
    let first = try #require(try await db.dirtyDays().first)
    let summary = DailySummary(day: first.day, values: [.steps: 12], valueSources: [.steps: .manual], computedAt: epoch)
    try await db.insert(heartRate: [sample(1)])
    #expect(try await db.commit(summary: summary, generation: first.generation) == false)
    let next = try #require(try await db.dirtyDays().first)
    #expect(try await db.commit(summary: summary, generation: next.generation))
    #expect(try await db.summary(for: first.day) == summary)
    #expect(try await db.dailyValues(metrics: [.steps], in: DayRange(first.day, first.day)) == [.steps: [first.day: 12]])
    #expect(try await db.firstRecordedDay() == first.day)
    try await db.insert(heartRate: [sample(2)])
    #expect(try await db.dirtyDays().first?.generation != first.generation)
}

@Test func concurrentWritesAndSubscribers() async throws {
    let db = try PulseDatabase.inMemory()
    var a = db.changes().makeAsyncIterator()
    var b = db.changes().makeAsyncIterator()
    try await withThrowingTaskGroup(of: Void.self) { group in
        for i in 0..<40 {
            group.addTask { _ = try await db.insert(heartRate: [sample(Double(i))]) }
        }
        try await group.waitForAll()
    }
    #expect(await a.next() == [.samples, .summaries])
    #expect(await b.next() == [.samples, .summaries])
    #expect(try await db.heartRateMinutes(in: window).first?.count == 40)
}

@Test func queryPlans() async throws {
    let db = try PulseDatabase.inMemory()
    try await db.writer.read { db in
        for (sql, index) in [
            (minuteSQL, "PRIMARY KEY"),
            ("SELECT day,value FROM daily_value WHERE metric='steps' AND day BETWEEN 1 AND 2", "chart"),
            ("SELECT payload FROM quantity WHERE kind='steps' AND start>=1 AND start<2", "quantity_time"),
            ("SELECT * FROM rr_run WHERE source='x' AND end>1 AND start<2", "rr_source"),
        ] {
            let plan = try Row.fetchAll(db, sql: "EXPLAIN QUERY PLAN " + sql.replacingOccurrences(of: "?", with: "1"))
            let details: [String] = plan.map { $0["detail"] }
            #expect(details.contains { $0.contains(index) && $0.contains("SEARCH") })
        }
    }
}

@Test func yearChart() async throws {
    let db = try PulseDatabase.inMemory()
    try await db.insert(heartRate: (0..<200_000).map { sample(Double($0) * 157) })
    let start = ContinuousClock.now
    let buckets = try await db.heartRateBuckets(
        in: .init(start: epoch, duration: 365 * 86400), bucket: 86400, priority: .init())
    let elapsed = start.duration(to: .now)
    #expect(buckets.count == 364)
    #expect(elapsed < .milliseconds(850))
    #expect(buckets.reduce(0) { $0 + $1.count } == 200_000)
}

@Test func rollbackDoesNotPublish() async throws {
    let db = try PulseDatabase.inMemory()
    var events = db.changes().makeAsyncIterator()
    let invalid = ImportBatch(
        key: "invalid", anchor: Data([1]), heartRate: [sample()],
        segments: [
            .init(externalID: "bad", stage: .rem, start: epoch, end: epoch, sourceID: .manual, timeZoneIdentifier: "UTC")
        ])
    await #expect(throws: (any Error).self) { try await db.commitImport(invalid) }
    try await db.setCheckpoint("later", data: Data([1]))
    #expect(await events.next() == [.settings])
    #expect(try await db.latestHeartRate() == nil)
}

@Test func replacementIsHalfOpenAndAtomic() async throws {
    let db = try PulseDatabase.inMemory()
    func steps(_ time: Date, _ count: Double) -> QuantitySample {
        .init(kind: .steps, start: time, value: count, sourceID: .healthKitMerged, origin: .healthKitImport)
    }
    let incoming = [steps(epoch, 6), steps(epoch.addingTimeInterval(3600), 5), steps(window.end, 7)]
    try await db.upsert(quantities: incoming)
    #expect(try await db.resolvedDailyBySource(kind: .steps, in: window) == [.healthKitMerged: 11])
    await #expect(throws: (any Error).self) {
        try await db.replaceQuantities(kind: .steps, source: .healthKitMerged, in: window, with: [steps(epoch, .nan)])
    }
    #expect(try await db.quantities(kind: .steps, in: window).count == 2)
    try await db.replaceQuantities(kind: .steps, source: .healthKitMerged, in: window, with: [])
    #expect(try await db.quantities(kind: .steps, in: .init(start: epoch, duration: 86401)) == [incoming[2]])
}
