import Foundation
import PulseCore
import PulseMetrics
import PulseStore
import Testing
@testable import PulseServices

private let start = Date(timeIntervalSince1970: 1_780_000_000)
private func at(_ seconds: Double) -> Date { start.addingTimeInterval(seconds) }

/// Straight north, `meters` from the origin.
private func point(_ seconds: Double, meters: Double, accuracy: Double = 5, altitude: Double? = nil, speed: Double? = 3) -> RoutePoint {
    RoutePoint(timestamp: at(seconds), latitude: 48 + meters / 111_195.08, longitude: 2, altitude: altitude, horizontalAccuracy: accuracy, speed: speed)
}

private func session(_ activity: ActivityType = .outdoorRun) -> WorkoutSession {
    WorkoutSession(activity: activity, start: start, timeZoneIdentifier: "Europe/Paris")
}

@Suite struct WorkoutClockTests {
    @Test func `active time leaves out every pause`() {
        var session = session()
        session.pause(at: at(100))
        #expect(session.activeTime(at: at(160)) == 100)
        session.resume(at: at(160))
        session.pause(at: at(200))
        session.resume(at: at(230))
        #expect(session.elapsed(at: at(300)) == 300)
        #expect(session.activeTime(at: at(300)) == 210)
        #expect(session.timerStart == at(90))
        session.finish(at: at(300))
        #expect(session.activeTime(at: at(9_999)) == 210)
        #expect(session.workout(sourceID: .derived)?.activeDuration == 210)
    }

    @Test func `finishing while paused ends the workout where the pause began`() throws {
        var session = session()
        session.pause(at: at(600))
        session.finish(at: at(2_000))
        let workout = try #require(session.workout(sourceID: .derived))
        #expect(workout.end == at(600))
        #expect(workout.pauses.isEmpty)
        #expect(workout.activeDuration == 600)
    }

    @Test func `repeated and out of place events change nothing`() {
        var session = session()
        session.resume(at: at(10))
        session.pause(at: at(50))
        session.pause(at: at(70))
        #expect(session.pausedAt == at(50))
        session.resume(at: at(90))
        session.resume(at: at(95))
        #expect(session.pauses == [DateInterval(start: at(50), end: at(90))])
        session.finish(at: at(100))
        session.pause(at: at(110))
        #expect(session.phase == .finished)
    }

    @Test func `a discarded session never becomes a workout`() {
        var session = session()
        session.discard()
        session.finish(at: at(100))
        #expect(session.phase == .discarded)
        #expect(session.workout(sourceID: .derived) == nil)
    }

    @Test func `a session is stale only after six quiet hours`() {
        var session = session()
        session.note(at(3_600))
        #expect(!session.isStale(at: at(3_600 + 6 * 3_600)))
        #expect(session.isStale(at: at(3_601 + 6 * 3_600)))
    }
}

@Suite struct WorkoutRouteTests {
    @Test func `splits interpolate between points and use active time`() throws {
        var session = session()
        // 4 m/s: one kilometre every 250 s.
        for second in stride(from: 0.0, through: 600, by: 3) { session.add(point(second, meters: second * 4)) }
        let splits = session.track.splits(every: 1000)
        #expect(splits.count == 3)
        #expect(abs(splits[0].duration - 250) < 0.5)
        #expect(abs(splits[1].duration - 250) < 0.5)
        #expect(splits[2].isPartial)
        #expect(abs(splits[2].distance - 400) < 1)
        #expect(abs(session.track.distance - 2_400) < 1)
        let miles = session.track.splits(every: UnitSystem.imperial.splitMeters)
        #expect(miles.count == 2)
        #expect(abs(miles[0].duration - 1609.344 / 4) < 0.5)
    }

    @Test func `splits follow a recorded distance that differs a little from the line`() {
        var session = session()
        for second in stride(from: 0.0, through: 600, by: 3) { session.add(point(second, meters: second * 4)) }
        // The line is 2,400 m; the recording says 2,200 m.
        let splits = session.track.splits(every: 1000, recorded: 2_200)
        #expect(splits.count == 3)
        #expect(abs(splits[0].duration - 250 * 2_400 / 2_200) < 0.5)
        #expect(abs(splits[0].distance - 1000) < 0.001)
        #expect(abs(splits.map(\.distance).reduce(0, +) - 2_200) < 1)
        // A total that cannot belong to the line is ignored.
        #expect(session.track.splits(every: 1000, recorded: 9_000) == session.track.splits(every: 1000))
    }

    @Test func `a split across a pause counts neither the rest nor the walk`() {
        var session = session()
        for second in stride(from: 0.0, through: 200, by: 2) { session.add(point(second, meters: second * 4)) }
        session.pause(at: at(200))
        // Points while paused are ignored, and so is the 300 m between pausing and resuming.
        session.add(point(300, meters: 1_000))
        session.resume(at: at(500))
        for second in stride(from: 500.0, through: 700, by: 2) { session.add(point(second, meters: 1_100 + (second - 500) * 4)) }
        #expect(abs(session.track.distance - 1_600) < 1)
        #expect(session.track.segments.count == 2)
        let splits = session.track.splits(every: 1000)
        #expect(abs(splits[0].duration - 250) < 1)
        #expect(splits[0].duration < 252)
    }

    @Test func `poor fixes, cached positions and jumps are left out`() {
        var session = session()
        #expect(session.add(point(-30, meters: 0)) == nil)
        session.add(point(0, meters: 0))
        #expect(session.add(point(3, meters: 10, accuracy: 80)) == .ignored(.inaccurate))
        #expect(session.add(point(3, meters: 10, accuracy: -1)) == .ignored(.inaccurate))
        #expect(session.add(point(4, meters: 900)) == .ignored(.jump))
        #expect(session.add(point(5, meters: 15)) == .added)
        #expect(session.add(point(5, meters: 20)) == .ignored(.outOfOrder))
        #expect(abs(session.track.distance - 15) < 0.1)
    }

    @Test func `a real relocation is accepted without counting the way there`() {
        var session = session()
        for second in 0..<10 { session.add(point(Double(second) * 2, meters: Double(second) * 6)) }
        let before = session.track.distance
        for step in 0..<6 { session.add(point(20 + Double(step) * 2, meters: 5_000 + Double(step) * 6)) }
        #expect(session.track.segments.count == 2)
        #expect(session.track.distance - before < 20)
    }

    @Test func `standing still adds no distance`() {
        var session = session(.walk)
        for second in 0..<300 { session.add(point(Double(second), meters: second.isMultiple(of: 2) ? 0 : 3.5, speed: 0)) }
        #expect(session.track.distance == 0)
    }

    @Test func `elevation gain ignores noise and counts climbs`() {
        var flat = session(), hill = session()
        for step in 0..<200 {
            let second = Double(step) * 3
            flat.add(point(second, meters: second * 3, altitude: 100 + (step.isMultiple(of: 2) ? 1.2 : -1.2)))
            hill.add(point(second, meters: second * 3, altitude: 100 + min(Double(step), 100) * 0.5))
        }
        #expect(flat.track.elevationGain == 0)
        #expect(abs(hill.track.elevationGain - 50) < 4)
    }

    @Test func `current pace follows recent movement and stops when standing`() throws {
        var session = session()
        for second in stride(from: 0.0, through: 120, by: 2) { session.add(point(second, meters: second * 2.5)) }
        let pace = try #require(session.track.recentPace(at: 120))
        #expect(abs(pace - 0.4) < 0.01)
        #expect(session.track.recentPace(at: 180) == nil)
    }

    @Test func `a stored route gives the same splits as the live one`() {
        var session = session()
        for second in stride(from: 0.0, through: 200, by: 2) { session.add(point(second, meters: second * 4)) }
        session.pause(at: at(200))
        session.resume(at: at(260))
        for second in stride(from: 260.0, through: 500, by: 2) { session.add(point(second, meters: 900 + (second - 260) * 4)) }
        let stored = RouteTrack(stored: session.track.points, start: start, pauses: session.pauses, activity: .outdoorRun)
        #expect(abs(stored.distance - session.track.distance) < 0.01)
        #expect(stored.splits(every: 1000).map { $0.duration.rounded() } == session.track.splits(every: 1000).map { $0.duration.rounded() })
    }
}

@Suite struct WorkoutRecoveryTests {
    @Test func `a session read back from the database continues exactly`() async throws {
        let database = try PulseDatabase.inMemory()
        var session = session()
        for second in stride(from: 0.0, through: 300, by: 3) {
            session.add(point(second, meters: second * 3, altitude: second.truncatingRemainder(dividingBy: 9) == 0 ? nil : 40 + second / 20, speed: second > 100 ? nil : 3))
        }
        session.pause(at: at(301.25))
        try await database.saveActiveSession(StoredWorkoutSession(session).encoded())

        let data = try #require(try await database.activeSession())
        var restored = try StoredWorkoutSession(data: data).session
        #expect(restored.track.samples == session.track.samples)
        #expect(restored.track.elevationGain == session.track.elevationGain)
        #expect(restored.pausedAt == session.pausedAt)
        #expect(restored.lastActivity == session.lastActivity)
        restored.resume(at: at(400))
        #expect(restored.activeTime(at: at(410)) == 311.25)

        // Whatever happened while the app was gone is unknown and is not counted.
        let before = restored.track.distance
        restored.add(point(410, meters: 2_000))
        #expect(restored.track.distance == before)
        #expect(restored.track.segments.count == 2)
    }

    @Test func `strength, rest and effort survive a restart`() throws {
        var session = WorkoutSession(activity: .strength, start: start, timeZoneIdentifier: "UTC", strength: log(["a": 2, "b": 2]))
        let first = session.strength.items[0].sets[0].id
        session.editStrength(at: at(5)) { $0.setWeight(61.234_969_95, for: first); $0.setRPE(8.5, for: first) }
        session.completeSet(first, at: at(60))
        let restored = try StoredWorkoutSession(data: StoredWorkoutSession(session).encoded()).session
        #expect(restored.strength == session.strength)
        #expect(restored.rest == session.rest)
        #expect(restored.rest?.remaining(at: at(90)) == 90)
    }

    @Test func `a long route stays small on disk`() throws {
        var session = session()
        for second in 0..<20_000 { session.add(point(Double(second) * 2, meters: Double(second) * 6)) }
        #expect(session.track.samples.count == 20_000)
        #expect(try StoredWorkoutSession(session).encoded().count < 800_000)
    }

    @Test func `damaged data is an error, not a crash`() {
        #expect(throws: (any Error).self) { try StoredWorkoutSession(data: Data([1, 2, 3])) }
    }
}

private func log(_ plan: KeyValuePairs<String, Int>, rest: Int = 120) -> StrengthLog {
    var log = StrengthLog()
    for (exercise, count) in plan { log.add(.init(exerciseID: exercise, restSeconds: rest, sets: (0..<count).map { _ in .init(weightKilograms: 60, reps: 8) })) }
    return log
}

@Suite struct WorkoutStrengthTests {
    @Test func `supersets alternate and rest only after the round`() throws {
        var session = WorkoutSession(activity: .strength, start: start, timeZoneIdentifier: "UTC", strength: log(["a": 1, "b": 3, "c": 2, "d": 1]))
        let b = session.strength.items[1], c = session.strength.items[2]
        session.editStrength(at: at(1)) { $0.linkWithNext(b.id); $0.setRest(90, for: c.id) }
        #expect(session.strength.blocks.map(\.count) == [1, 2, 1])
        let order = session.strength.performanceOrder
        #expect(Array(order[1...5]) == [b.sets[0].id, c.sets[0].id, b.sets[1].id, c.sets[1].id, b.sets[2].id])

        session.completeSet(order[0], at: at(10))
        #expect(session.rest?.end == at(130))
        #expect(session.strength.nextSetID == b.sets[0].id)
        session.completeSet(b.sets[0].id, at: at(140))
        #expect(session.rest == nil)
        #expect(session.strength.nextSetID == c.sets[0].id)
        session.completeSet(c.sets[0].id, at: at(170))
        // The longer rest of the group applies.
        #expect(session.rest?.end == at(290))
        #expect(session.strength.nextSetID == b.sets[1].id)
    }

    @Test func `warm-ups of a superset come first`() {
        var log = log(["a": 2, "b": 2])
        log.linkWithNext(log.items[0].id)
        log.addWarmup(to: log.items[0].id)
        let a = log.items[0].sets.map(\.id), b = log.items[1].sets.map(\.id)
        #expect(log.items[0].sets[0].weightKilograms == 30)
        #expect(log.performanceOrder == [a[0], a[1], b[0], a[2], b[1]])
    }

    @Test func `moving an exercise out of its superset dissolves the group`() {
        var log = log(["a": 1, "b": 1, "c": 1])
        log.linkWithNext(log.items[0].id)
        #expect(log.items.map(\.supersetGroup) == [1, 1, nil])
        log.moveItems(from: [0], to: 3)
        #expect(log.items.map(\.exerciseID) == ["b", "c", "a"])
        #expect(log.items.allSatisfy { $0.supersetGroup == nil })
    }

    @Test func `three exercises can share one superset`() {
        var log = log(["a": 1, "b": 1, "c": 1])
        log.linkWithNext(log.items[1].id)
        log.linkWithNext(log.items[0].id)
        #expect(log.items.map(\.supersetGroup) == [1, 1, 1])
        log.unlink(log.items[2].id)
        #expect(log.items.map(\.supersetGroup) == [1, 1, nil])
    }

    @Test func `a new weight carries over to open sets that matched`() {
        var log = log(["a": 3])
        let sets = log.items[0].sets.map(\.id)
        log.complete(sets[0], at: start)
        log.setWeight(65, for: sets[1])
        #expect(log.items[0].sets.map(\.weightKilograms) == [60, 65, 65])
        log.setWeight(70, for: sets[2])
        #expect(log.items[0].sets.map(\.weightKilograms) == [60, 65, 70])
    }

    @Test func `replacing keeps what was done`() {
        var log = log(["a": 2])
        let set = log.items[0].sets[0].id
        log.complete(set, at: start)
        log.replaceItem(log.items[0].id, with: .init(exerciseID: "z", sets: [.init()]))
        #expect(log.items.map(\.exerciseID) == ["a", "z"])
        #expect(log.items[0].sets.map(\.id) == [set])
    }

    @Test func `only completed sets are stored, in order`() {
        var log = log(["a": 2, "b": 1, "c": 2])
        log.complete(log.items[2].sets[1].id, at: at(9))
        log.complete(log.items[0].sets[0].id, at: at(3))
        let id = UUID(), sets = log.exerciseSets(workoutID: id)
        #expect(sets.map(\.exerciseID) == ["a", "c"])
        #expect(sets.map(\.exerciseOrder) == [0, 1])
        #expect(sets.allSatisfy { $0.setOrder == 0 && $0.workoutID == id })
        #expect(StrengthLog(sets: sets).exerciseSets(workoutID: id) == sets)
        #expect(log.volumeKilograms == StrengthMath.volume(sets: sets))
    }

    @Test func `the rest timer can be moved and ends itself`() {
        var session = WorkoutSession(activity: .strength, start: start, timeZoneIdentifier: "UTC", strength: log(["a": 2]))
        session.completeSet(session.strength.items[0].sets[0].id, at: at(0))
        session.adjustRest(by: 15, at: at(10))
        #expect(session.rest?.remaining(at: at(10)) == 125)
        session.adjustRest(by: -15, at: at(10))
        session.adjustRest(by: -200, at: at(10))
        #expect(session.rest == nil)
        session.completeSet(session.strength.items[0].sets[1].id, at: at(20))
        #expect(session.rest == nil, "nothing left to rest for")
    }

    @Test func `previous performance includes warm-ups and lines sets up by kind`() {
        let old = UUID(), new = UUID()
        func row(_ workout: UUID, _ order: Int, _ kind: SetKind, _ weight: Double, _ seconds: Double) -> ExerciseSet {
            ExerciseSet(workoutID: workout, exerciseID: "a", exerciseOrder: 0, setOrder: order, kind: kind, reps: 5, weightKilograms: weight, completedAt: at(seconds))
        }
        let sets = [row(old, 0, .working, 50, 0), row(new, 0, .warmup, 30, 1_000), row(new, 1, .working, 60, 1_100), row(new, 2, .working, 62.5, 1_200)]
        let latest = PreviousPerformance.latest(exerciseID: "a", in: sets)
        #expect(latest.map(\.weightKilograms) == [30, 60, 62.5])
        #expect(PreviousPerformance.match(kind: .working, position: 1, in: latest)?.weightKilograms == 62.5)
        #expect(PreviousPerformance.match(kind: .working, position: 5, in: latest)?.weightKilograms == 62.5)
        #expect(PreviousPerformance.latest(exerciseID: "a", in: sets, excluding: new).map(\.weightKilograms) == [50])
        let template = WorkoutTemplate(name: "T", entries: [.init(exerciseID: "a", warmupSets: 1, workingSets: 2, targetReps: 5, targetWeightKilograms: 40)])
        #expect(StrengthLog(template: template, previous: ["a": latest]).items[0].sets.map(\.weightKilograms) == [30, 60, 62.5])
        #expect(StrengthLog(template: template, previous: [:]).items[0].sets.map(\.weightKilograms) == [20, 40, 40])
    }
}

@Suite struct WorkoutUnitTests {
    @Test(arguments: WeightUnit.allCases, Equipment.allCases)
    func `stepping up and down returns to the same kilograms`(unit: WeightUnit, equipment: Equipment) {
        let step = unit.increment(for: equipment)
        let first = unit.stepped(kilograms: 60, by: 1, increment: step)
        var value = first
        for _ in 0..<500 { value = unit.stepped(kilograms: value, by: 1, increment: step) }
        for _ in 0..<500 { value = unit.stepped(kilograms: value, by: -1, increment: step) }
        #expect(value == first)
        #expect(unit.stepped(kilograms: 1, by: -5, increment: step) == 0)
    }

    @Test func `a typed number is shown again unchanged`() {
        for quarter in 0...2_000 {
            let typed = Double(quarter) / 4
            for unit in WeightUnit.allCases { #expect(unit.shown(kilograms: unit.kilograms(shown: typed)) == typed) }
        }
        #expect(abs(WeightUnit.pounds.kilograms(shown: 135) - 61.234_969_95) < 1e-9)
    }
}

@Suite struct WorkoutLoadTests {
    @Test func `live load matches the load from stored minutes`() throws {
        let zones = HeartRateZones(lowerBounds: [119, 133, 146, 160, 174], resting: 50, maximum: 188, isMaximumEstimated: false)
        let source = SourceID("s")
        var live = LiveLoad(zones: zones, sex: .male)
        for second in 1...1_200 { live.add(bpm: 150, at: at(Double(second)), sourceID: source) }
        let minutes = (0..<20).map { HeartRateBucket(start: at(Double($0) * 60), duration: 60, average: 150, minimum: 150, maximum: 150, count: 60, sourceID: source) }
        let stored = try #require(StrainModel.workoutStrain(buckets: minutes, pauses: [], zones: zones, sex: .male))
        let score = try #require(live.score)
        #expect(abs(score.score - stored.score) < 0.1)

        var recovered = LiveLoad(zones: zones, sex: .male)
        recovered.seed(minutes: minutes, in: DateInterval(start: start, duration: 1_200), pauses: [])
        #expect(abs((recovered.score?.score ?? 0) - stored.score) < 0.1)
        // A long silence is not filled with the next reading.
        recovered.add(bpm: 150, at: at(3_000), sourceID: source)
        #expect((recovered.score?.trimp ?? 0) - stored.trimp < 0.1)
    }

    @Test func `heart rate summary excludes pauses and time outside the workout`() throws {
        func minute(_ index: Double, _ bpm: Double) -> HeartRateBucket {
            HeartRateBucket(start: at(index * 60), duration: 60, average: bpm, minimum: bpm, maximum: bpm + 5, count: 60, sourceID: .derived)
        }
        let minutes = [minute(-1, 60), minute(0, 120), minute(1, 90), minute(2, 160), minute(3, 200)]
        let summary = try #require(minutes.heartRateSummary(in: DateInterval(start: at(0), end: at(180)), pauses: [DateInterval(start: at(60), end: at(120))]))
        #expect(summary.average == 140)
        #expect(summary.maximum == 165)
        #expect([HeartRateBucket]().heartRateSummary(in: DateInterval(start: at(0), end: at(180)), pauses: []) == nil)
    }
}
