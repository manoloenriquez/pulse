import Foundation
import PulseCore
import Testing
@testable import PulseStore

private let zone = TimeZone(identifier: "Asia/Manila")!
private let a = SourceID("a"), b = SourceID("b")
private let monday = LocalDay("2026-12-21")!

private func at(_ offset: Int, _ hour: Double) -> Date { (monday + offset).start(in: zone).addingTimeInterval(hour * 3600) }

private func night(_ from: Date, _ to: Date, source: SourceID = a, id: UUID = UUID()) -> SleepSession {
    SleepSession(id: id, start: from, end: to, origin: .imported, sourceID: source, timeZoneIdentifier: zone.identifier,
                 stages: [.init(stage: .core, start: from, end: to)])
}

private func store() async throws -> PulseDatabase {
    let db = try PulseDatabase.inMemory()
    try await db.recordTimeZone(zone, at: at(-400, 0))
    for id in [a, b] { try await db.upsert(source: DataSource(id: id, kind: .healthKit, name: id.rawValue)) }
    try await db.adoptDayStarts()
    return db
}

private func clean(_ db: PulseDatabase) async throws {
    for day in try await db.dirtyDays() { try await db.commit(summary: DailySummary(day: day.day), generation: day.generation) }
}

@Test func aNightThatArrivesLaterMovesBothDays() async throws {
    let db = try await store()
    let workout = Workout(activity: .strength, start: at(1, 0.5), end: at(1, 1.5), timeZoneIdentifier: zone.identifier, origin: .manual, sourceID: .manual)
    try await db.save(workout: workout)
    #expect(try await db.dirtyDays().map(\.day) == [monday], "after midnight is still Monday")
    try await clean(db)

    let sleep = night(at(1, 5), at(1, 11))
    try await db.upsert(sleep: sleep)
    #expect(try await db.dayTimeline().start(of: monday + 1) == at(1, 5))
    #expect(try await db.dirtyDays().map(\.day) == [monday, monday + 1])
    try await clean(db)

    try await db.deleteSleep(id: sleep.id)
    #expect(try await db.dayTimeline().start(of: monday + 1) == at(1, 4))
    #expect(try await db.dirtyDays().map(\.day) == [monday, monday + 1])
}

@Test func theNightFollowsThePreferredSource() async throws {
    let db = try await store()
    try await db.upsert(sleep: night(at(0, -1), at(0, 7), source: a))
    try await db.upsert(sleep: night(at(0, -2), at(0, 7), source: b))
    let both = try await db.dayTimeline().start(of: monday)
    let other: SourceID = both == at(0, -1) ? a : b
    try await clean(db)
    var priority = SourcePriority()
    priority.disabled = [other]
    try await db.setSetting(.sourcePriority, priority)
    #expect(try await db.dayTimeline().start(of: monday) == (other == a ? at(0, -2) : at(0, -1)))
    #expect(try await Set(db.dirtyDays().map(\.day)).isSuperset(of: [monday - 1, monday]))
}

@Test func anOlderStoreIsRecalculatedOnceWithoutLosingItsFirstHours() async throws {
    let db = try await store()
    // As the version before left it: a workout at half past midnight counted for Tuesday, and Monday has nothing.
    try await db.save(workout: Workout(activity: .strength, start: at(1, 0.5), end: at(1, 1), timeZoneIdentifier: zone.identifier, origin: .manual, sourceID: .manual))
    try await db.writer.write { try $0.execute(sql: "DELETE FROM settings WHERE key LIKE 'dayStarts%'; DELETE FROM dirty_day; DELETE FROM daily_summary") }
    try await db.commit(summary: DailySummary(day: monday + 1), generation: nil)
    try await db.adoptDayStarts()
    #expect(try await db.dirtyDays().map(\.day) == [monday, monday + 1])
    try await clean(db)
    try await db.adoptDayStarts()
    #expect(try await db.dirtyDays().isEmpty)
    // Saving the profile again does not reach further back each time.
    try await db.setSetting(.profile, UserProfile(name: "Sam"))
    #expect(try await db.dirtyDays().map(\.day) == [monday, monday + 1])
}

@Test func aLaterWakeTimeMovesDaysWithoutANight() async throws {
    let db = try await store()
    try await db.save(workout: Workout(activity: .strength, start: at(1, 5), end: at(1, 6), timeZoneIdentifier: zone.identifier, origin: .manual, sourceID: .manual))
    #expect(try await db.dirtyDays().map(\.day) == [monday + 1])
    try await clean(db)
    try await db.setSetting(.profile, UserProfile(typicalWakeMinutes: 600))
    #expect(try await db.dayTimeline().day(for: at(1, 5)) == monday)
    #expect(try await db.dirtyDays().map(\.day) == [monday, monday + 1])
}

@Test func aDeletedNightGivesTheDayBeforeItsEveningBack() async throws {
    let db = try await store()
    try await db.setSetting(.profile, UserProfile(typicalWakeMinutes: 1_200))
    let sleep = night(at(1, 15), at(2, 1))
    try await db.upsert(sleep: sleep)
    try await db.save(workout: Workout(activity: .strength, start: at(1, 16), end: at(1, 16.5), timeZoneIdentifier: zone.identifier, origin: .manual, sourceID: .manual))
    try await clean(db)
    try await db.deleteSleep(id: sleep.id)
    #expect(try await db.dayTimeline().day(for: at(1, 16)) == monday)
    #expect(try await db.dirtyDays().map(\.day).contains(monday))
}

@Test func aNapCountsAsSomethingThatHappenedTheDayBefore() async throws {
    let db = try await store()
    try await db.setSetting(.profile, UserProfile(typicalWakeMinutes: 60))
    var nap = night(at(1, 1), at(1, 2))
    nap.isNap = true
    try await db.upsert(sleep: nap)
    try await clean(db)
    try await db.writer.write { try $0.execute(sql: "DELETE FROM daily_summary WHERE day=?", arguments: [monday.ordinal]) }
    try await db.setSetting(.profile, UserProfile(typicalWakeMinutes: 420))
    #expect(try await db.dirtyDays().map(\.day).contains(monday))
}

@Test func aReadingOverManyDaysIsNotLost() async throws {
    let db = try await store()
    try await db.upsert(quantities: [QuantitySample(kind: .restingHeartRate, start: at(0, 5), end: at(5, 5), value: 51, sourceID: a, origin: .healthKitImport)])
    let days = try await db.dayTimeline()
    let found = try await DayRange(monday - 3, monday + 6).days.asyncFilter { try await !db.quantities(kind: .restingHeartRate, in: days.interval(for: $0)).isEmpty }
    #expect(found == [monday])
}

private extension Array {
    func asyncFilter(_ isIncluded: (Element) async throws -> Bool) async rethrows -> [Element] {
        var result: [Element] = []
        for element in self where try await isIncluded(element) { result.append(element) }
        return result
    }
}

@Test func readingsThatCoverADayBelongToTheirMiddle() async throws {
    let db = try await store()
    try await db.upsert(sleep: night(at(1, 2), at(1, 9)))
    let resting = QuantitySample(kind: .restingHeartRate, start: at(1, 0), end: at(1, 23.9), value: 51, sourceID: a, origin: .healthKitImport)
    let steps = QuantitySample(kind: .steps, start: at(1, 1), end: at(1, 2), value: 900, sourceID: a, origin: .healthKitImport)
    try await db.upsert(quantities: [resting, steps])
    let days = try await db.dayTimeline()
    #expect(try await db.resolvedDaily(kind: .restingHeartRate, in: days.interval(for: monday + 1), priority: .init())?.value == 51)
    #expect(try await db.resolvedDaily(kind: .restingHeartRate, in: days.interval(for: monday), priority: .init()) == nil)
    #expect(try await db.quantities(kind: .restingHeartRate, in: days.interval(for: monday + 1)).count == 1)
    #expect(try await db.resolvedDaily(kind: .steps, in: days.interval(for: monday), priority: .init())?.value == 900)
    #expect(try await db.resolvedDaily(kind: .steps, in: days.interval(for: monday + 1), priority: .init()) == nil)
}

@Test func recordingStaysQuickAfterYearsOfNights() async throws {
    let db = try await store()
    let nights = Dictionary(uniqueKeysWithValues: (0..<3650).map { (monday - $0, at(-$0, -1)) })
    try await db.writer.write { try $0.store(nights: nights) }
    #expect(try await db.dayTimeline().dayStarts?.nights == nights)
    let clock = ContinuousClock()
    let time = try await clock.measure {
        for index in 0..<100 {
            _ = try await db.insert(heartRate: [HeartRateSample(timestamp: at(0, 12) + Double(index), bpm: 60, sourceID: a, origin: .liveBluetooth)])
        }
    }
    print("one write with ten years of nights: \(time / 100)")
    #expect(time < .seconds(5))
}
