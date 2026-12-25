import Foundation
import PulseCore
import PulseMetrics
import PulseStore
import Synchronization
import Testing
@testable import PulseServices

@Suite struct HousekeepingTests {
    /// The second moment is 23:50 in Paris, so that the limit falls into a night.
    @Test(arguments: [1_780_000_000, 1_780_005_000.0])
    func `trimming raw data keeps nightly values and scores`(moment: Double) async throws {
        let now = Date(timeIntervalSince1970: moment)
        let zone = try #require(TimeZone(identifier: "Europe/Paris"))
        let database = try PulseDatabase.inMemory()
        try await DemoSeeder(database: database).seedIfNeeded(now: now, timeZone: zone, dayCount: 24)
        let rollup = RollupCoordinator(database: database, now: { now })
        try await rollup.refresh()
        let today = LocalDay(now, in: zone)
        let range = DayRange(endingAt: today, count: 24)
        let before = try await database.dailyValues(metrics: [.hrvRMSSD], in: range)[.hrvRMSSD] ?? [:]
        #expect(before.count > 10)
        let scores: Set<MetricID> = Set(MetricID.allCases).subtracting([.hrvRMSSD, .hrvSDNN, .stress])
        let scoresBefore = try await database.dailyValues(metrics: scores, in: range)

        let summaries = try await database.summaries(in: range)
        try await database.trimRawData(olderThan: 5, now: now)
        // Kept values exist for nights that lost intervals, and for no other.
        let nights = try await database.quantities(kind: .hrvRMSSD, in: DateInterval(start: range.first.start(in: zone), end: now)).filter { $0.origin == .derived }
        #expect(nights.count > 5)
        for night in nights {
            let sleep = try #require(summaries.first { $0.day == LocalDay(night.start, in: zone) }?.sleep.value)
            #expect(sleep.bedtime < now.addingTimeInterval(-5 * 86_400), "Nothing of that night was old enough")
        }
        // Nothing new is known about the trimmed days, so nothing is calculated again.
        #expect(try await database.dirtyDays().isEmpty)
        #expect(try await database.summaries(in: range) == summaries)

        // Should an old day be calculated again later, only stress has to do without the intervals.
        try await database.markDirty(from: range.first)
        try await rollup.refresh()

        let after = try await database.dailyValues(metrics: [.hrvRMSSD], in: range)[.hrvRMSSD] ?? [:]
        #expect(Set(after.keys) == Set(before.keys))
        for (day, value) in before { #expect(abs((after[day] ?? 0) - value) < 0.01, "\(day) \(today - day) days ago: \(value) became \(String(describing: after[day]))") }
        let scoresAfter = try await database.dailyValues(metrics: scores, in: range)
        for (metric, values) in scoresBefore {
            let changed = values.filter { abs((scoresAfter[metric]?[$0.key] ?? .infinity) - $0.value) > 0.05 }
            #expect(changed.isEmpty, "\(metric): \(changed.count) of \(values.count) changed")
        }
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

    /// A reading arrives after the plan was made, on a day the plan already covers. The days after it depend on it too.
    @Test func `a change during a recalculation reaches the days after it`() async throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000), today = LocalDay(now, in: .gmt)
        @Sendable func night(_ day: LocalDay) -> SleepSession {
            let start = day.start(in: .gmt)
            return SleepSession(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000\(10 + (today - day))")!, start: start, end: start.addingTimeInterval(5 * 3600),
                                origin: .manual, sourceID: .manual, timeZoneIdentifier: "GMT")
        }
        func store() async throws -> PulseDatabase {
            let database = try PulseDatabase.inMemory()
            try await database.recordTimeZone(.gmt, at: .distantPast)
            try await database.upsert(source: .manual)
            // Reaches day 20 before today. The later one is on day 30, which reaches today.
            try await database.upsert(sleep: night(today - 80))
            return database
        }
        let database = try await store(), expected = try await store()
        let isLate = Mutex(false)
        try await RollupCoordinator(database: database, now: { now }).refresh { _ in
            guard isLate.withLock({ let was = $0; $0 = true; return !was }) else { return }
            let done = DispatchSemaphore(value: 0)
            Task.detached { try? await database.upsert(sleep: night(today - 30)); done.signal() }
            done.wait()
        }
        try await expected.upsert(sleep: night(today - 30))
        try await RollupCoordinator(database: expected, now: { now }).refresh()
        let range = DayRange(today - 80, today)
        #expect(try await database.dirtyDays().isEmpty)
        #expect(try await database.summary(for: today - 30)?.sleep.value != nil)
        #expect(try await database.summaries(in: range) == expected.summaries(in: range))
    }

    @Test func `whoever has to wait for a recalculation gets it completed`() async throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000), today = LocalDay(now, in: .gmt)
        let database = try PulseDatabase.inMemory()
        try await database.recordTimeZone(.gmt, at: .distantPast)
        try await database.markDirty(from: today - 40)
        let rollup = RollupCoordinator(database: database, now: { now })
        let (started, signal) = AsyncStream.makeStream(of: Void.self)
        async let first: Void = rollup.refresh { _ in signal.yield() }
        for await _ in started { break }
        try await rollup.finishRefresh()
        #expect(try await database.dirtyDays().isEmpty)
        try await first
    }

    /// Yesterday evening's numbers were for a day still going on. Nothing new arrives, yet the day has to be finished.
    @Test func `a day calculated while it was going on is finished later`() async throws {
        let zone = TimeZone.gmt, day = try #require(LocalDay("2026-06-10"))
        let database = try PulseDatabase.inMemory()
        try await database.recordTimeZone(zone, at: .distantPast)
        try await database.upsert(source: .manual)
        let noon = day.start(in: zone).addingTimeInterval(12 * 3600)
        _ = try await database.insert(heartRate: (0..<180).map {
            HeartRateSample(timestamp: noon.addingTimeInterval(Double($0 - 180) * 60), bpm: 70, sourceID: .manual, origin: .liveBluetooth)
        })
        try await RollupCoordinator(database: database, now: { noon }).refresh()
        #expect(try await database.summary(for: day)?.computedAt == noon)
        #expect(try await database.dirtyDays().isEmpty)

        let later = noon.addingTimeInterval(3 * 86_400)
        try await RollupCoordinator(database: database, now: { later }).refresh()
        // Without a recorded night a day ends three hours before the usual wake time.
        let end = day.start(in: zone).addingTimeInterval(86_400 + 4 * 3600)
        #expect(try await database.summary(for: day)?.computedAt == end)
        #expect(try await database.summaries(in: DayRange(day, day + 3)).count == 4)
        #expect(try await database.dirtyDays().isEmpty)

        // Even the last fraction of a second counts.
        var early = try #require(try await database.summary(for: day + 2))
        early.computedAt = end.addingTimeInterval(2 * 86_400 - 0.4)
        try await database.commit(summary: early, generation: nil)
        try await RollupCoordinator(database: database, now: { later }).refresh()
        #expect(try await database.summary(for: day + 2)?.computedAt == end.addingTimeInterval(2 * 86_400))
    }

    @Test func `a source that is off changes no score`() async throws {
        let day = try #require(LocalDay("2026-06-10")), start = day.start(in: .gmt), now = start.addingTimeInterval(20 * 3600)
        let database = try PulseDatabase.inMemory()
        try await database.recordTimeZone(.gmt, at: .distantPast)
        for id in ["watch", "strap"] { try await database.upsert(source: DataSource(id: SourceID(id), kind: .healthKit, name: id)) }
        let run = Workout(activity: .outdoorRun, start: start.addingTimeInterval(36_000), end: start.addingTimeInterval(39_600),
                          timeZoneIdentifier: "GMT", origin: .imported, sourceID: SourceID("watch"), externalID: "x")
        try await database.save(workout: run)
        let rollup = RollupCoordinator(database: database, now: { now })
        try await rollup.refresh()
        #expect(try await database.summary(for: day)?.values[.workoutMinutes] == 60)
        try await database.setSetting(.sourcePriority, SourcePriority(disabled: [SourceID("watch")]))
        try await rollup.refresh()
        #expect(try await database.summary(for: day)?.values[.workoutMinutes] == nil)
    }

    /// A sensor can lose a single notification, which cannot be told apart from a late one. Two beats that are really
    /// one beat apart then count as neighbours. This measures what that does to a night's HRV.
    @Test func `one lost beat in every five minutes barely moves HRV`() async throws {
        let now = Date(timeIntervalSince1970: 1_780_000_000), zone = TimeZone.gmt
        let database = try PulseDatabase.inMemory()
        try await DemoSeeder(database: database).seedIfNeeded(now: now, timeZone: zone, dayCount: 12)
        var checked = 0
        for day in DayRange(endingAt: LocalDay(now, in: zone), count: 10).days {
            guard let night = try await database.sleepSessions(endingIn: database.dayTimeline().interval(for: day)).mainNight else { continue }
            let runs = try await database.rrRuns(in: night.interval)
            guard let whole = HRVAnalyzer.overnight(runs: runs, sleep: night) else { continue }
            var elapsed = 0.0
            let lossy = runs.map { run in
                var run = run
                run.milliseconds = run.milliseconds.filter { beat in
                    elapsed += Double(beat)
                    if elapsed >= 300_000 { elapsed -= 300_000; return false }
                    return true
                }
                return run
            }
            let measured = try #require(HRVAnalyzer.overnight(runs: lossy, sleep: night))
            #expect(abs(measured.rmssd / whole.rmssd - 1) < 0.01, "\(whole.rmssd) became \(measured.rmssd)")
            checked += 1
        }
        #expect(checked >= 5)
    }
}
