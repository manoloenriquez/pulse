import Foundation
import PulseCore
import PulseMetrics
import PulseStore
import Testing
@testable import PulseServices

private let zone = TimeZone(identifier: "Asia/Manila")!, monday = LocalDay("2026-12-21")!, tuesday = monday + 1
private func at(_ hour: Double, _ day: LocalDay = monday) -> Date { day.start(in: zone).addingTimeInterval(hour * 3600) }

/// When a night may be estimated without asking, and when not.
struct SleepEstimateRuleTests {
    /// Hours after Monday's midnight and the heart rate from then on. `nil` means nothing was recorded.
    private func estimate(_ course: [(Double, Double?)], until: Double, wake: Int = 420, resting: Double? = 50, seenAwake: Double? = nil)
        -> SleepSuggestion.Estimate? {
        let window = SleepSuggestion.Window(day: tuesday, timeline: TimeZoneTimeline(timeZone: zone), usualWakeMinutes: wake)
        var buckets: [HeartRateBucket] = []
        for minute in Int(course[0].0 * 60)..<Int(until * 60) {
            guard let rate = course.last(where: { $0.0 * 60 <= Double(minute) })?.1 else { continue }
            let start = at(0) + Double(minute) * 60, bpm = rate + Double(minute % 3)
            guard start >= window.readings.start, start < window.readings.end else { continue }
            buckets.append(HeartRateBucket(start: start, duration: 60, average: bpm, minimum: bpm, maximum: bpm, count: 60, sourceID: SourceID("s")))
        }
        return SleepSuggestion.estimate(buckets: buckets, restingHeartRate: resting, window: window, seenAwake: seenAwake.map { at($0) })
    }

    private func isClose(_ date: Date?, _ hour: Double) -> Bool { date.map { abs($0.timeIntervalSince(at(hour))) <= 600 } == true }

    @Test func `a night counts once waking up is on record`() {
        let course: [(Double, Double?)] = [(18, 75), (25, 51), (32.5, 72)]
        #expect(estimate(course, until: 32) == nil, "still asleep")
        #expect(estimate(course, until: 32.7) == nil, "could still be a restless moment")
        #expect(estimate(course, until: 32.6, seenAwake: 32.55) != nil, "the user is looking at the app")
        let night = estimate(course, until: 34)
        #expect(isClose(night?.interval.start, 25) && isClose(night?.interval.end, 32.5))
        #expect(night?.stages.map(\.stage) == [.asleepUnspecified])
    }

    @Test func `a recording that begins or ends during the night is not a whole night`() {
        #expect(estimate([(25, 51), (32, 72)], until: 34) == nil, "falling asleep was not recorded")
        #expect(estimate([(18, 75), (24, 51), (28, nil)], until: 34) == nil, "the connection ended at four")
        #expect(estimate([(18, 75), (24, 51), (28, nil), (32, 72)], until: 34, seenAwake: 33) == nil)
        // Too little in between.
        #expect(estimate([(18, 75), (23, 51), (24.6, nil), (25.5, 51), (27.1, nil), (28, 51), (29, nil), (29.4, 51), (31.1, 72)], until: 33) == nil)
    }

    @Test func `being up for a while is part of the night, an evening on the sofa is not`() throws {
        let broken = try #require(estimate([(18, 75), (23, 51), (27, 72), (27.6, 51), (31, 74)], until: 33))
        #expect(isClose(broken.interval.start, 23) && isClose(broken.interval.end, 31))
        #expect(broken.stages.map(\.stage) == [.asleepUnspecified, .awake, .asleepUnspecified])
        #expect(broken.stages.map(\.end).dropLast() == broken.stages.map(\.start).dropFirst())
        // Without readings in between, nothing is claimed about that time.
        let lost = try #require(estimate([(18, 75), (23, 51), (27, nil), (27.6, 51), (31, 74)], until: 33))
        #expect(lost.stages.map(\.stage) == [.asleepUnspecified, .asleepUnspecified])
        #expect(isClose(estimate([(18, 52), (22, 72), (22.8, 51), (31, 74)], until: 33)?.interval.start, 22.8))
        #expect(isClose(estimate([(18, 75), (23, 51), (29, 74), (32, 52), (33.2, 74)], until: 35)?.interval.end, 29))
    }

    @Test func `minutes without readings count against an edge`() {
        let course: [(Double, Double?)] = [(18, 75), (25, 51), (25.1, nil), (25.5, 51), (32, 72)]
        #expect(isClose(estimate(course, until: 34)?.interval.start, 25.5), "six calm minutes, then nothing for 24")
        #expect(isClose(estimate([(18, 75), (25, 51), (31.4, nil), (31.8, 51), (31.9, 72)], until: 34)?.interval.end, 31.4))
    }

    @Test func `waking up at midnight belongs to the next day`() {
        // Usually up at nine in the evening. Tuesday 20:00 to Wednesday 00:00.
        #expect(estimate([(33, 75), (44, 51), (48, nil)], until: 48, wake: 1260, seenAwake: 48) == nil)
        #expect(estimate([(33, 75), (43, 51), (47, 75)], until: 49, wake: 1260) != nil)
    }

    @Test func `quiet hours at other times are not a night`() {
        #expect(estimate([(18, 52), (23, 75)], until: 36, resting: nil) == nil, "ended the day before")
        #expect(estimate([(31, 75), (33.5, 62), (38, 78)], until: 40, resting: nil) == nil, "a morning at the desk, first day with a sensor")
        #expect(estimate([(18, 80)], until: 36, resting: 52) == nil, "awake all night")
        // Someone who usually gets up at three in the afternoon.
        #expect(isClose(estimate([(27, 75), (31, 51), (39, 74)], until: 41, wake: 900)?.interval.start, 31))
    }

    @Test func `estimates of simulated nights are close to the real ones`() async throws {
        let paris = try #require(TimeZone(identifier: "Europe/Paris"))
        let physiology = DemoPhysiology(now: Date(timeIntervalSince1970: 1_780_000_000), homeTimeZone: paris, dayCount: 40)
        let timeline = TimeZoneTimeline(timeZone: paris)
        var samples: [HeartRateSample] = [], nights: [SleepSession] = []
        try await physiology.forEachDay { _, day in
            samples += day.heartRate
            nights += day.sleep.filter { !$0.isNap }
        }
        let minutes = Dictionary(grouping: samples) { Int($0.timestamp.timeIntervalSince1970 / 60) }
        let buckets = minutes.sorted { $0.key < $1.key }.map { key, values in
            HeartRateBucket(start: Date(timeIntervalSince1970: Double(key) * 60), duration: 60, average: values.map(\.bpm).reduce(0, +) / Double(values.count),
                            minimum: 0, maximum: 0, count: values.count, sourceID: SourceID("s"))
        }
        var errors: [Double] = []
        for night in nights {
            let window = SleepSuggestion.Window(day: timeline.day(for: night.end), timeline: timeline, usualWakeMinutes: 420)
            let near = buckets.filter { $0.start >= window.readings.start && $0.start < window.readings.end }
            guard let guess = SleepSuggestion.estimate(buckets: near, restingHeartRate: nil, window: window) else { continue }
            errors += [abs(guess.interval.start.timeIntervalSince(night.start)) / 60, abs(guess.interval.end.timeIntervalSince(night.end)) / 60]
        }
        #expect(errors.count >= nights.count * 2 * 7 / 10, "\(errors.count / 2) of \(nights.count)")
        #expect(errors.sorted()[errors.count / 2] < 20)
        #expect(errors.sorted()[errors.count * 9 / 10] < 60, "\(errors.sorted().suffix(8))")
    }
}

/// From a night of heart rate to the scores of the day, without anything that records sleep.
struct SleepEstimateTests {
    private let band = SourceID.bluetooth(UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!), watch = SourceID("healthkit.watch")

    private func heart(_ from: Double, _ to: Double, _ bpm: Double) -> [HeartRateSample] {
        stride(from: at(from).timeIntervalSince1970, to: at(to).timeIntervalSince1970, by: 30).map {
            HeartRateSample(timestamp: Date(timeIntervalSince1970: $0), bpm: bpm + ($0 / 60).truncatingRemainder(dividingBy: 3), sourceID: band, origin: .liveBluetooth)
        }
    }

    /// Up on Monday, a run after midnight, asleep from two to nine.
    private func store() async throws -> PulseDatabase {
        let database = try PulseDatabase.inMemory()
        try await database.recordTimeZone(zone, at: at(0, monday - 30))
        try await database.setSetting(.profile, UserProfile(birthDate: at(0, monday - 12_000), manualMaximumHeartRate: 190, manualRestingHeartRate: 50))
        try await database.upsert(source: DataSource(id: band, kind: .whoop, name: "Band", deviceID: UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")))
        try await database.upsert(source: DataSource(id: watch, kind: .garmin, name: "Watch"))
        _ = try await database.insert(heartRate: heart(9, 24.5, 75) + heart(24.5, 25.5, 160) + heart(25.5, 26, 80) + heart(26, 33, 51))
        return database
    }

    private func refresh(_ database: PulseDatabase, _ hour: Double, isOpen: Bool = false) async throws {
        try await RollupCoordinator(database: database, now: { at(hour) }).refresh(seenAwake: isOpen ? at(hour) : nil)
    }

    private func night(_ database: PulseDatabase) async throws -> SleepSession? {
        try await database.sleepSessions(endingIn: database.dayTimeline().interval(for: tuesday), priority: database.setting(.sourcePriority)).mainNight
    }

    private func measured(_ from: Double, _ to: Double, stage: SleepStage = .core) -> SleepSegment {
        SleepSegment(externalID: "n\(from)", stage: stage, start: at(from), end: at(to), sourceID: watch, timeZoneIdentifier: zone.identifier)
    }

    @Test func `opening the app after waking up starts the new day with its scores`() async throws {
        let database = try await store()
        try await refresh(database, 32.9)
        #expect(try await night(database) == nil, "still asleep")
        _ = try await database.insert(heartRate: heart(33, 33.1, 70))
        try await refresh(database, 33.1, isOpen: true)

        let found = try #require(try await night(database))
        #expect(found.isEstimated && !found.hasStages && !found.isNap)
        #expect(abs(found.start.timeIntervalSince(at(26))) < 900 && abs(found.end.timeIntervalSince(at(33))) < 600)
        let timeline = try await database.dayTimeline()
        #expect(timeline.day(for: at(33.1)) == tuesday && timeline.day(for: at(25.4)) == monday, "the run stays with Monday")
        let summary = try #require(try await database.summary(for: tuesday))
        let sleep = try #require(summary.sleep.value)
        #expect(abs(sleep.asleepMinutes - 420) < 20)
        #expect(summary.sleep.provenance?.confidence == .low)
        #expect(summary.sleep.provenance?.limitations.contains { $0.contains("estimated from heart rate") } == true)
        #expect(summary.valueSources[.sleepDuration] == .estimatedSleep)
        #expect(summary.values[.restingHeartRate] != nil)
        #expect(try await database.dirtyDays().isEmpty)
    }

    @Test func `another calculation with the same readings changes nothing`() async throws {
        let database = try await store()
        _ = try await database.insert(heartRate: heart(33, 34, 72))
        try await refresh(database, 34)
        let first = try #require(try await night(database))
        _ = try await database.insert(heartRate: heart(34, 35, 72))
        let changes = database.changes()
        try await refresh(database, 35)
        #expect(try await night(database) == first)
        try await database.setSetting(SettingKey("done", defaultValue: false), true)
        for await domains in changes {
            #expect(!domains.contains(.sleep), "would start the next calculation, without end")
            if domains.contains(.settings) { break }
        }
    }

    @Test func `sleep that was measured takes over, however late, and time in bed alone does not`() async throws {
        let database = try await store()
        _ = try await database.insert(heartRate: heart(33, 34, 72))
        try await database.importSleep(segments: [measured(25.8, 33.2, stage: .inBed)])
        try await refresh(database, 34)
        #expect(try await night(database)?.isEstimated == true)
        #expect(try await database.summary(for: tuesday)?.sleep.value != nil)

        try await database.importSleep(segments: [measured(26.3, 32.8)])
        #expect(try await night(database)?.sourceID == watch, "even before anything is calculated")
        try await refresh(database, 36)
        #expect(try await database.summary(for: tuesday)?.valueSources[.sleepDuration] == watch)
        #expect(try await database.dayTimeline().start(of: tuesday) == at(26.3))

        // Ranking heart rate or sleep sources never puts an estimate first.
        try await database.setSetting(.sourcePriority, SourcePriority(sleepOrder: [.healthKit, .whoop]))
        try await refresh(database, 36)
        #expect(try await night(database)?.sourceID == watch)
    }

    @Test func `the user has the last word`() async throws {
        let database = try await store()
        _ = try await database.insert(heartRate: heart(33, 34, 72))
        try await refresh(database, 34)
        let estimated = try #require(try await night(database))
        let own = SleepSession(start: at(27), end: at(33), origin: .manual, sourceID: .manual, timeZoneIdentifier: zone.identifier, isUserEdited: true)
        try await database.upsert(sleep: own)
        try await refresh(database, 34.1)
        #expect(try await night(database)?.id == own.id)
        try await database.deleteSleep(id: own.id)
        try await refresh(database, 34.2)
        #expect(try await night(database)?.id == estimated.id)
        try await database.deleteSleep(id: estimated.id)
        _ = try await database.insert(heartRate: heart(34, 35, 72))
        try await refresh(database, 35, isOpen: true)
        #expect(try await night(database) == nil, "removed for good")
    }

    @Test func `a night at other hours replaces the estimate of that day, also weeks later`() async throws {
        let database = try await store()
        _ = try await database.insert(heartRate: heart(33, 34, 72))
        try await refresh(database, 34)
        let estimated = try #require(try await night(database))
        let own = SleepSession(start: at(22), end: at(25.5), origin: .manual, sourceID: .manual, timeZoneIdentifier: zone.identifier, isUserEdited: true)
        try await database.upsert(sleep: own)
        try await refresh(database, 34.1)
        #expect(try await night(database)?.id == own.id)
        #expect(try await database.sleepIntervals(overlapping: DateInterval(start: at(20), end: at(36))) == [own.interval])
        try await database.deleteSleep(id: own.id)
        #expect(try await night(database) == estimated)

        let later = 24.0 * 20
        try await refresh(database, later)
        try await database.importSleep(segments: [measured(22, 25.5)])
        try await refresh(database, later)
        #expect(try await night(database)?.sourceID == watch)
        #expect(try await database.summary(for: tuesday)?.valueSources[.sleepDuration] == watch)
        #expect(try await database.dayTimeline().start(of: tuesday) == at(22))
        #expect(try await database.dirtyDays().isEmpty)
    }

    @Test func `a doze that was recorded does not take the place of the night around it`() async throws {
        let database = try await store()
        _ = try await database.insert(heartRate: heart(33, 34, 72))
        try await database.importSleep(segments: [measured(32, 32.7)])
        try await refresh(database, 34)
        #expect(try await night(database)?.isEstimated == true)
    }

    @Test func `a nap the user adds leaves the estimate alone, a short night replaces it`() async throws {
        let database = try await store()
        _ = try await database.insert(heartRate: heart(33, 34, 72))
        try await refresh(database, 34)
        let nap = SleepSession(start: at(32.5), end: at(33.2), isNap: true, origin: .manual, sourceID: .manual, timeZoneIdentifier: zone.identifier, isUserEdited: true)
        try await database.upsert(sleep: nap)
        try await refresh(database, 34)
        #expect(try await night(database)?.isEstimated == true)
        #expect(try await database.summary(for: tuesday)?.sleep.value?.napMinutes == 0, "not counted twice")
        try await database.deleteSleep(id: nap.id)
        let short = SleepSession(start: at(28), end: at(29), origin: .manual, sourceID: .manual, timeZoneIdentifier: zone.identifier, isUserEdited: true)
        try await database.upsert(sleep: short)
        #expect(try await night(database)?.id == short.id)
    }

    @Test func `nights that touch the day of an estimate`() async throws {
        let database = try await store()
        _ = try await database.insert(heartRate: heart(33, 34, 72))
        try await refresh(database, 34)
        // Monday's own night, connected to Tuesday's estimate only by hours in bed.
        try await database.importSleep(segments: [measured(20, 23.5)])
        let bed = SourceID("healthkit.bed")
        try await database.upsert(source: DataSource(id: bed, kind: .healthKit, name: "Bed"))
        try await database.importSleep(segments: [SleepSegment(externalID: "bed", stage: .inBed, start: at(23), end: at(27), sourceID: bed, timeZoneIdentifier: zone.identifier)])
        let all = try await database.sleepSessions(endingIn: DateInterval(start: at(20), end: at(40)), priority: SourcePriority())
        #expect(all.map(\.sourceID) == [watch, .estimatedSleep])
        // Over exactly at midnight, it is Tuesday's night.
        try await database.importSleep(segments: [measured(20, 24)])
        let midnight = try await database.sleepSessions(endingIn: DateInterval(start: at(20), end: at(40)), priority: SourcePriority())
        #expect(midnight.map(\.isEstimated) == [false])
    }

    @Test func `readings deleted during the calculation do not come back as a night`() async throws {
        let database = try await store()
        _ = try await database.insert(heartRate: heart(33, 34, 72))
        try await refresh(database, 34)
        let estimate = try #require(try await night(database)), revision = try await database.revision()
        try await database.deleteDevice(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!, deleteData: true)
        #expect(try await !database.save(estimate: estimate, for: tuesday, revision: revision))
        #expect(try await night(database) == nil)
    }

    @Test func `an estimate goes with the heart rate it came from`() async throws {
        let database = try await store()
        _ = try await database.insert(heartRate: heart(33, 34, 72))
        try await refresh(database, 34)
        try await database.setSetting(.sourcePriority, SourcePriority(disabled: [band]))
        #expect(try await night(database) == nil)
        try await database.setSetting(.sourcePriority, SourcePriority(disabled: [.estimatedSleep]))
        try await refresh(database, 34)
        #expect(try await night(database) == nil)
        try await database.setSetting(.sourcePriority, SourcePriority())
        try await refresh(database, 34)
        #expect(try await night(database) != nil)
        try await database.deleteDevice(id: UUID(uuidString: "00000000-0000-0000-0000-0000000000AA")!, deleteData: true)
        #expect(try await database.sleepSessions(in: DateInterval(start: at(0), end: at(48))).isEmpty)
    }

    @Test func `nights from before this version are looked at once`() async throws {
        let database = try await store()
        _ = try await database.insert(heartRate: heart(33, 34, 72))
        for day in try await database.dirtyDays() { try await database.commit(summary: DailySummary(day: day.day), generation: day.generation) }
        try await refresh(database, 24 * 4 + 12)
        #expect(try await night(database)?.isEstimated == true)
        #expect(try await database.summary(for: tuesday)?.sleep.value != nil)
    }
}
