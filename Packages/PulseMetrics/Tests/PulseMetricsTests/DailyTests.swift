import Foundation
import PulseCore
import Testing
@testable import PulseMetrics

let engine = DailyMetricsEngine()

func sampled(_ d: LocalDay, rmssd: Double = 50, rhr: Double = 60, sensor: SourceID = source) -> DayInputs {
    var data = input(d)
    data.quantities[.hrvRMSSD] = .init(value: rmssd, sourceID: sensor, sampleCount: 1)
    data.quantities[.restingHeartRate] = .init(value: rhr, sourceID: sensor, sampleCount: 1)
    return data
}

func baselineRows(_ count: Int = 14) -> [DailySummary] {
    (1...count).reversed().map { engine.summarize(sampled(day - $0), history: []) }
}

@Test func neutralAndExactContributions() throws {
    let rows = baselineRows()
    // f(0) = 100/(1 + exp(-0.55)), independently evaluated in Python.
    let summary = engine.summarize(sampled(day), history: rows)
    let score = try #require(summary.recovery.value)
    #expect(abs(score.score - 63.41355910108007) < 1e-10)
    #expect(score.contributions.allSatisfy { abs($0.points) < 1e-10 })
    #expect(score.missing.contains(.sleep))
    #expect(summary.recovery.provenance?.confidence == .medium)
    // One usable vital at its center is just as neutral as two.
    var only = sampled(day)
    only.quantities[.hrvRMSSD] = nil
    let one = try #require(engine.summarize(only, history: rows).recovery.value)
    #expect(one.score == RecoveryModel.neutral)
    #expect(one.contributions.first?.weight == 1)
    let mixed = try #require(engine.summarize(sampled(day, rmssd: 70, rhr: 63), history: rows).recovery.value)
    #expect(mixed.score == RecoveryModel.neutral + mixed.contributions.map(\.points).reduce(0, +))
    #expect(mixed.contributions.first?.points ?? 0 > 0)
    #expect(mixed.contributions.last?.points ?? 0 < 0)
}

@Test func calibrationAndSourceSwitch() throws {
    let other = SourceID("other")
    let rows = baselineRows(7)
    #expect(engine.summarize(sampled(day), history: Array(rows.dropFirst())).recovery.reason == .calibrating(have: 6, need: 7))
    let switched = sampled(day, rmssd: 30, sensor: other)
    #expect(engine.summarize(switched, history: rows).recovery.reason == .calibrating(have: 0, need: 7))
    let paired = rows.map { row in
        var data = sampled(row.day)
        data.quantitiesBySource[.hrvRMSSD] = [other: 30]
        return engine.summarize(data, history: [])
    }
    let available = engine.summarize(switched, history: paired)
    let center = try #require(available.baselines[.hrvRMSSD]?.center)
    #expect(abs(center - 30) < 1e-10)
    #expect(available.recovery.provenance?.sourceIDs == [other])
    let stale = engine.summarize(sampled(day + 20), history: rows)
    #expect(stale.recovery.reason == .calibrating(have: 0, need: 3))
    let ancient = engine.summarize(sampled(day + 61), history: rows)
    #expect(ancient.recovery.reason == .calibrating(have: 0, need: 7))
}

@Test func alternateVitalsHaveTheirOwnBaselines() throws {
    var rows = [DailySummary]()
    for offset in (0...7).reversed() {
        var data = input(day - offset)
        data.quantities[.hrvRMSSD] = .init(value: 0, sourceID: source, sampleCount: 1)
        data.quantities[.hrvSDNN] = .init(value: 45, sourceID: source, sampleCount: 1)
        data.morningHRV = .init(value: 25, sourceID: source, sampleCount: 1)
        data.quantities[.respiratoryRate] = .init(value: 15, sourceID: source, sampleCount: 1)
        data.quantities[.wristTemperature] = .init(value: 35, sourceID: source, sampleCount: 1)
        data.quantities[.steps] = .init(value: 8000, sourceID: source, sampleCount: 1)
        data.sleepSessions = [night(wake: data.interval.start.addingTimeInterval(25200))]
        rows.append(engine.summarize(data, history: rows))
    }
    let last = try #require(rows.last)
    #expect(last.values[.hrvRMSSD] == nil)
    #expect(last.recovery.value?.contributions.first?.metric == .hrvMorning)
    for metric: MetricID in [.respiratoryRate, .wristTemperature, .steps, .sleepDuration, .hrvSDNN, .hrvMorning] {
        #expect(last.baselines[metric]?.count == 7)
    }
}

@Test func sleepNeedDebtAndBedtime() throws {
    let wake = date.addingTimeInterval(7 * 3600)
    var old = input(day - 2)
    old.sleepSessions = [night(380, wake: wake.addingTimeInterval(-172800))]
    let previous = engine.summarize(old, history: [])
    var d = input()
    d.sleepSessions = [night(400), night(20, wake: date.addingTimeInterval(43200), nap: true)]
    let current = engine.summarize(d, history: [previous])
    let sleep = try #require(current.sleep.value)
    // Yesterday was missing. 100 minutes at age 1 yesterday, age 2 today, plus 60 today.
    #expect(abs(sleep.needMinutes - (480 + 90.0 / 7)) < 1e-10)
    #expect(sleep.debtMinutes == 141)
    let debt = SleepPlanner.debt(through: day, goalMinutes: 480, summaries: [previous, current])
    #expect(debt.missingNights == 12 && debt.minutes == 141)
    d.sleepSessions = [night(200)]
    #expect(engine.summarize(d, history: [previous]).sleep.value?.needMinutes == sleep.needMinutes)
    #expect(SleepPlanner.need(on: day, goalMinutes: 480, history: [previous, current]) == sleep.needMinutes)
    #expect(SleepPlanner.suggestedBedtime(wakeTime: wake, needMinutes: 480, history: []) == wake.addingTimeInterval(-495 * 60))
    d.sleepSessions = [night(500)]
    d.sleepSessions[0].hasInBedTimes = true
    d.sleepSessions[0].reportedAwakeMinutes = 20
    let logged = engine.summarize(d, history: [])
    #expect(SleepPlanner.suggestedBedtime(wakeTime: wake.addingTimeInterval(86400), needMinutes: 480, history: [logged])
            == wake.addingTimeInterval(86400 - 500 * 60))
}

@Test func consistencyAcrossMidnightAndTravel() throws {
    var rows = [DailySummary]()
    for offset in (0..<6).reversed() {
        let east = offset.isMultiple(of: 2)
        let zone = east ? "Asia/Manila" : "GMT"
        let tz = try #require(TimeZone(identifier: zone))
        let local = day - offset
        var d = input(local)
        let start = local.start(in: tz)
        d.interval = DateInterval(start: start, duration: 86400)
        d.asOf = d.interval.end
        // Local bedtimes 23:45 and 00:15. Both clock dispersions are sqrt(-2 ln cos(pi/48)) × 720/pi.
        d.sleepSessions = [night(wake: start.addingTimeInterval(28800 + (east ? 900 : -900)), zone: zone)]
        rows.append(engine.summarize(d, history: rows))
    }
    let value = try #require(rows.last?.sleep.value?.consistency)
    let sd = sqrt(-2 * log(cos(Double.pi / 48))) * 720 / Double.pi
    #expect(abs(value - 100 * exp(-pow(sd / 85, 2))) < 1e-9)
    #expect(abs(value - 97) < 0.2)
    #expect(rows[3].sleep.value?.consistency == nil)
}

@Test func napOnlyAndInBedOnly() {
    var d = input()
    d.sleepSessions = [night(20, nap: true)]
    let nap = engine.summarize(d, history: [])
    #expect(nap.values[.napMinutes] == 20 && nap.sleep.value == nil && nap.energy.value == nil)
    d.sleepSessions = [night()]
    d.sleepSessions[0].origin = .imported
    d.sleepSessions[0].hasInBedTimes = true
    let inBed = engine.summarize(d, history: [])
    #expect(inBed.sleep.reason == .missingInputs([.sleepDuration]))
    #expect(inBed.values[.sleepDuration] == nil && inBed.values[.sleep] == nil)
}

@Test func stressExclusions() throws {
    var d = input(hours: 4)
    d.heartRate = (0..<240).map { bucket($0) }
    d.asleepIntervals = [.init(start: date, duration: 900)]
    d.workouts = [.init(activity: .cycling, start: date.addingTimeInterval(900), end: date.addingTimeInterval(1800),
                        timeZoneIdentifier: "GMT", origin: .tracked, sourceID: source)]
    d.activeIntervals = [.init(start: date.addingTimeInterval(3600), duration: 60)]
    d.heartRate[75] = bucket(75, 120)
    d.heartRate.removeSubrange(90..<98)
    let result = engine.summarize(d, history: []).stress
    let value = try #require(result.value)
    // 16 minus asleep, workout+two cooldown windows, steps, high reserve and sparse window = 9.
    #expect(value.windows.count == 9)
    #expect(value.excludedActiveMinutes == 75)
    #expect(value.windows.first?.start == date.addingTimeInterval(105 * 60))
    #expect(abs(value.level - 100 * 15.0 / 35) < 1e-9)
    #expect(result.provenance?.confidence == .low)
    d.asOf = date.addingTimeInterval(3 * 3600)
    #expect(engine.summarize(d, history: []).stress.value == nil)
}

@Test func energyDrainsAndNapsRecharge() throws {
    var d = input(hours: 18)
    d.sleepSessions = [night(384)]
    let plain = engine.summarize(d, history: [])
    let level = try #require(plain.energy.value)
    #expect(level.startingLevel == 80 && level.level == 60) // 80 - 11 × 2 = 58 rounded.
    #expect(zip(level.curve, level.curve.dropFirst()).allSatisfy { $0.level >= $1.level })
    d.sleepSessions.append(night(60, wake: date.addingTimeInterval(15 * 3600), nap: true))
    let nap = engine.summarize(d, history: [])
    #expect(nap.energy.value?.startingLevel == level.startingLevel)
    #expect(nap.energy.value?.level == 70) // 80 - 10 × 2 + 12 = 72.
    #expect(nap.sleep.value?.sufficiency == plain.sleep.value?.sufficiency)
    d.heartRate = (420..<480).map { bucket($0, 130) }
    let effort = try #require(engine.summarize(d, history: []).energy.value)
    #expect(effort.level == 60) // 72 - .20 × 60 × .91340646 = 61.04.
    #expect(effort.curve.last?.time == d.asOf)
}

@Test func loadSkipsMissingDays() throws {
    var rows = [DailySummary]()
    for i in (0...14).reversed() {
        var d = input(day - i, hours: 1)
        if i != 3 { d.heartRate = (0..<60).map { bucket($0, 130, start: d.interval.start) } }
        rows.append(engine.summarize(d, history: rows))
    }
    #expect(rows[13].load.reason == .calibrating(have: 13, need: 14))
    let load = try #require(rows.last?.load.value)
    // EWMA of a constant series is unchanged, even across a gap.
    #expect(abs(load.acute - 60 * 0.9134064561294066) < 1e-8)
    #expect(abs(load.acute - load.chronic) < 1e-9)
}

@Test func fullDayPerformance() {
    var d = input()
    d.heartRate = (0..<1440).map { bucket($0, 70 + Double($0 % 50)) }
    d.sleepSessions = [night()]
    d.asleepIntervals = (0..<420).map { DateInterval(start: date.addingTimeInterval(Double($0) * 60), duration: 55) }
    let history = baselineRows(60)
    let iterations = 20
    let start = ContinuousClock.now
    var checksum = 0.0
    for _ in 0..<iterations { checksum += engine.summarize(d, history: history).strain.value?.score ?? 0 }
    let elapsed = ContinuousClock.now - start
    print("Mean wall time for 1440 HR buckets: \(elapsed / iterations)")
    #expect(checksum > 0)
    #if DEBUG
    #expect(elapsed < .seconds(10))
    #else
    #expect(elapsed < .seconds(1))
    #endif
}

@Test func unfinishedDayDefersMissingJudgments() {
    var d = input(hours: 5)
    d.sleepSessions = [night()]
    d.heartRate = (0..<1440).map { bucket($0, $0 < 300 ? 70 : 150) }
    d.asleepIntervals = d.sleepSessions.map(\.interval)
    let row = engine.summarize(d, history: [])
    #expect(row.recovery.reason == .notYet && row.sleep.reason == .notYet)
    #expect(row.energy.reason == .notYet && row.stress.reason == .notYet)
    #expect(row.strain.value?.trimp == 0 && row.values[.heartRate] == 70)
    #expect(row.values[.sleepDuration] == nil)
    #expect(CoachingEngine.recommendations(today: row, history: [], profile: profile, asOf: d.asOf).isEmpty)
}

@Test func overnightVitalsAndSameSourceDaytimeRR() throws {
    var d = input(hours: 10)
    let sleep = night()
    d.sleepSessions = [sleep]
    d.sleepHeartRate = (0..<480).map { bucket($0, 60, start: sleep.start) }
    let nightRR = (0..<900).map { Float($0.isMultiple(of: 2) ? 980 : 1020) }
    let wakingRR = (0..<7200).map { Float($0.isMultiple(of: 2) ? 990 : 1010) }
    d.sleepRR = [.init(start: sleep.start, milliseconds: nightRR, sourceID: source, origin: .liveBluetooth)]
    d.daytimeRR = [.init(start: sleep.end, milliseconds: wakingRR, sourceID: source, origin: .liveBluetooth)]
    d.heartRate = (0..<120).map { bucket($0, 80, start: sleep.end) }
    let rows = baselineRows()
    let row = engine.summarize(d, history: rows)
    #expect(row.values[.hrvRMSSD] == 40 && row.values[.restingHeartRate] == 60)
    #expect(row.recovery.provenance?.limitations.contains { $0.contains("estimated") } == true)
    // HR alone gives 100 × 15/35. Daytime RMSSD of 20 against 50 adds 40 × (1 - 20/50).
    let mixed = try #require(row.stress.value)
    #expect(abs(mixed.level - (60 * 15.0 / 35 + 24)) < 1e-8)
    d.daytimeRR[0].sourceID = SourceID("unknown")
    let other = try #require(engine.summarize(d, history: rows).stress.value)
    #expect(abs(other.level - 100 * 15.0 / 35) < 1e-8)
}

@Test func trainingLoadUsesEarlierDaysAndCapsTheBonus() throws {
    var rows = [DailySummary]()
    for i in (1...8).reversed() {
        var d = sampled(day - i)
        d.asOf = d.interval.start.addingTimeInterval(3600)
        d.heartRate = (0..<60).map { bucket($0, i == 1 ? 75 : 130, start: d.interval.start) }
        rows.append(engine.summarize(d, history: rows))
    }
    let scored = engine.summarize(sampled(day), history: rows)
    let contribution = try #require(scored.recovery.value?.contributions.first { $0.metric == .trainingLoad })
    #expect(contribution.baseline?.count == 7)
    #expect(contribution.value == 0 && contribution.points > 0)
    // The vitals are neutral. Yesterday adds .10 × .5, divided by total weight .75.
    let expected = 100 / (1 + exp(-(0.55 + 1.15 / 15)))
    let recovery = try #require(scored.recovery.value)
    #expect(abs(recovery.score - expected) < 1e-10)
}
