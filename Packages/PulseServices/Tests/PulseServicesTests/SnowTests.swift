import Foundation
import PulseCore
import PulseStore
import Testing
@testable import PulseServices

private let start = Date(timeIntervalSince1970: 1_780_000_000)

/// A day on the slopes, written as movements. Positions are off by a few metres, as they are on a mountain.
private struct Slope {
    var points: [RoutePoint] = []
    var time = 0.0, x = 0.0, altitude = 2000.0
    var random = SeededGenerator(seed: 5)
    var noise = 1.5

    mutating func move(_ seconds: Double, speed: Double, climb: Double, records: Bool = true) {
        for _ in 0..<Int(seconds) {
            time += 1
            x += speed
            altitude += climb
            guard records else { continue }
            points.append(RoutePoint(timestamp: start + time, latitude: 46 + (x + .random(in: -noise...noise, using: &random)) / 111_195.08, longitude: 7,
                                     altitude: altitude + .random(in: -noise...noise, using: &random), horizontalAccuracy: 5, speed: speed))
        }
    }

    func session(_ activity: ActivityType = .downhillSkiing) -> WorkoutSession {
        var session = WorkoutSession(activity: activity, start: start, timeZoneIdentifier: "Europe/Zurich")
        for point in points { session.add(point) }
        return session
    }
}

private struct SeededGenerator: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

@Suite struct SnowTests {
    /// Lift of 300 m, wait, run with a stop and a small rise, queue, lift, second run.
    private func day() -> Slope {
        var slope = Slope()
        slope.move(300, speed: 2.5, climb: 1)
        slope.move(60, speed: 0, climb: 0)
        slope.move(100, speed: 12, climb: -1.5)
        slope.move(90, speed: 0, climb: 0)
        slope.move(20, speed: 5, climb: 0.5)
        slope.move(80, speed: 14, climb: -2)
        slope.move(240, speed: 0, climb: 0)
        slope.move(300, speed: 2.5, climb: 1)
        slope.move(150, speed: 15, climb: -2)
        return slope
    }

    @Test func `runs are what happens between lifts`() throws {
        let track = day().session().track
        let snow = SnowAnalysis(track)
        #expect(snow.runs.count == 2)
        let first = try #require(snow.runs.first), second = try #require(snow.runs.last)
        #expect(abs(first.descent - 300) < 12 && abs(second.descent - 300) < 12)
        #expect(abs(first.distance - 2420) < 80 && abs(second.distance - 2250) < 60)
        #expect(abs(first.duration - 200) < 12, "The stop on the slope is no skiing time")
        #expect(abs(snow.liftTime - 600) < 25)
        let speed = try #require(snow.maximumSpeed)
        #expect(speed > 14.5 && speed < 17)
        #expect(snow.moment == .descending)
    }

    @Test func `the record of a ski day leaves the lifts out`() throws {
        var session = day().session()
        session.finish(at: start + 1500)
        let workout = try #require(session.workout(sourceID: .derived))
        let distance = try #require(workout.distanceMeters)
        #expect(distance < 4800 && session.track.distance > 6000)
        #expect(workout[.runs] == 2 && workout.elevationGainMeters == nil)
        #expect(try #require(workout[.elevationLoss]) > 570)

        // Saved, read back and analysed again, as the detail screen does.
        let stored = RouteTrack(stored: session.track.points, start: start, pauses: session.pauses, activity: .downhillSkiing)
        #expect(SnowAnalysis(stored) == SnowAnalysis(session.track))
    }

    @Test func `walking up is not a lift`() {
        var slope = Slope()
        slope.move(1200, speed: 0.7, climb: 0.15)
        slope.move(120, speed: 10, climb: -1.5)
        let snow = SnowAnalysis(slope.session().track)
        #expect(snow.runs.count == 1 && snow.liftTime == 0)
    }

    @Test func `a gondola without signal separates runs and adds nothing`() {
        var slope = Slope()
        slope.move(150, speed: 12, climb: -2)
        slope.move(400, speed: 2, climb: 0.75, records: false)
        slope.move(150, speed: 12, climb: -2)
        var snow = SnowAnalysis(slope.session().track)
        #expect(snow.runs.count == 2 && snow.liftTime == 0)
        #expect(abs(snow.distance - 3600) < 80 && snow.maximumSpeed.map { $0 < 15 } == true)

        // Down by gondola while paused is no run.
        slope = Slope()
        slope.move(60, speed: 2.5, climb: 1)
        slope.move(300, speed: 5, climb: -1.5, records: false)
        slope.move(60, speed: 2.5, climb: 0)
        snow = SnowAnalysis(slope.session().track)
        #expect(snow.runs.isEmpty)
    }

    @Test func `flat ground and noise make no runs`() throws {
        var slope = Slope()
        slope.noise = 6
        slope.move(1800, speed: 1.5, climb: 0)
        var session = slope.session()
        #expect(SnowAnalysis(session.track).runs.isEmpty)
        session.finish(at: start + 1800)
        let workout = try #require(session.workout(sourceID: .derived))
        #expect(workout.distanceMeters == nil && workout.details == nil, "Unknown, not zero")
        // Without any altitude nothing can be said either.
        var flat = WorkoutSession(activity: .snowboarding, start: start, timeZoneIdentifier: "UTC")
        for var point in day().points { point.altitude = nil; flat.add(point) }
        #expect(SnowAnalysis(flat.track).runs.isEmpty)
    }

    @Test(.timeLimit(.minutes(1))) func `a long day is quick`() {
        var slope = Slope()
        for _ in 0..<20 {
            slope.move(600, speed: 2.5, climb: 0.7)
            slope.move(400, speed: 11, climb: -1.05)
        }
        let track = slope.session().track
        #expect(track.samples.count > 10_000)
        let clock = ContinuousClock().measure { #expect(SnowAnalysis(track).runs.count == 20) }
        #expect(clock < .milliseconds(500))
    }

    @Test func `other sports keep their whole distance and gain a descent`() throws {
        var session = day().session(.mountainBiking)
        session.finish(at: start + 1500)
        let workout = try #require(session.workout(sourceID: .derived))
        #expect(workout[.runs] == nil && workout.elevationGainMeters != nil)
        #expect(abs(try #require(workout[.elevationLoss]) - 610) < 40)
    }

    @Test func `breaks in the line survive storing`() {
        var slope = Slope()
        slope.move(60, speed: 3, climb: 0)
        var session = slope.session(.outdoorRun)
        session.pause(at: start + 60)
        session.resume(at: start + 61)
        session.add(RoutePoint(timestamp: start + 65, latitude: 46.002, longitude: 7, horizontalAccuracy: 5))
        #expect(session.track.points.filter { $0.startsSegment == true }.count == 1)
        // Even without knowing about the pause.
        let stored = RouteTrack(stored: session.track.points, start: start, pauses: [], activity: .outdoorRun)
        #expect(stored.segments.count == 2 && stored.distance == session.track.distance)
    }

    /// The limits lie in the saved session as numbers. This is how the first version wrote them.
    @Test func `a session saved by the first version is still read`() throws {
        var session = WorkoutSession(activity: .cycling, start: start, timeZoneIdentifier: "UTC")
        session.add(RoutePoint(timestamp: start + 1, latitude: 46, longitude: 7, horizontalAccuracy: 5))
        var plist = try #require(try PropertyListSerialization.propertyList(from: StoredWorkoutSession(session).encoded(), format: nil) as? [String: Any])
        var inner = try #require(plist["session"] as? [String: Any]), track = try #require(inner["track"] as? [String: Any])
        #expect(Set(track.keys) == ["limits", "epoch", "packed"])
        track["limits"] = ["maximumSpeed": 32.0, "minimumStep": 8.0]
        inner["track"] = track
        plist["session"] = inner
        let restored = try StoredWorkoutSession(data: PropertyListSerialization.data(fromPropertyList: plist, format: .binary, options: 0)).session
        #expect(restored.activity == .cycling && restored.track.limits == session.track.limits)
        #expect(restored.track.samples == session.track.samples)
    }
}

struct SecondReadingTests {
    private func ski() -> HealthWorkout {
        var workout = HealthWorkout(activity: .downhillSkiing)
        workout.details = [.elevationLoss: 4200]
        return workout
    }

    /// As the first version left them: stored, with its own idea of the activity, and Apple Health read to the end.
    @Test func `older imports learn what they were, and deleted ones stay away`() async throws {
        let db = try PulseDatabase.inMemory()
        let source = HealthFixture([.workout])
        let old = record(.workout(ski()), duration: 3600), deleted = record(.workout(ski()), start: healthDate + 7200, duration: 3600)
        for (item, title) in [(old, "Other workout"), (deleted, "Other workout")] {
            try await db.save(workout: Workout(id: item.id, activity: .custom, title: title, start: item.start, end: item.end, timeZoneIdentifier: "GMT",
                                               origin: .imported, sourceID: watch.dataSource.id, externalID: item.id.uuidString))
        }
        try await db.deleteWorkout(id: deleted.id)
        try await db.setCheckpoint("health.v1.workout", data: Data(#"{"since":0,"anchor":"AQ==","received":true,"pendingRoutes":[],"maxRuns":1}"#.utf8))
        await source.enqueue(.workout, [old, deleted])

        let engine = HealthSyncEngine(database: db, source: source)
        let report = await engine.sync()
        #expect(report.failed.isEmpty && !report.interrupted)
        let stored = try #require(try await db.workout(id: old.id))
        #expect(stored.activity == .downhillSkiing && stored.title == nil && stored[.elevationLoss] == 4200)
        #expect(try await db.workout(id: deleted.id) == nil)
        #expect(await source.routes.isEmpty)

        // Once is enough, until more kinds of data were asked for.
        let requests = await source.requests[.workout]?.count
        _ = await engine.sync()
        #expect(await source.requests[.workout]?.count == requests.map { $0 + 1 })
        try await engine.requestSecondReading()
        _ = await engine.sync()
        #expect(await source.requests[.workout]?.count == requests.map { $0 + 3 })
    }

    @Test func `a first import is not read twice`() async throws {
        let db = try PulseDatabase.inMemory()
        let source = HealthFixture([.workout])
        await source.enqueue(.workout, [record(.workout(ski()))])
        _ = await HealthSyncEngine(database: db, source: source).sync()
        #expect(await source.requests[.workout] == [0])
    }

    @Test func `an interrupted second reading carries on`() async throws {
        let db = try PulseDatabase.inMemory()
        let source = HealthFixture([.workout])
        let first = record(.workout(ski()), duration: 3600), second = record(.workout(ski()), start: healthDate + 7200, duration: 3600)
        for item in [first, second] {
            try await db.save(workout: Workout(id: item.id, activity: .custom, title: "Other workout", start: item.start, end: item.end,
                                               timeZoneIdentifier: "GMT", origin: .imported, sourceID: watch.dataSource.id, externalID: item.id.uuidString))
        }
        try await db.setCheckpoint("health.v1.workout", data: Data(#"{"since":0,"anchor":"Ag==","received":true,"pendingRoutes":[],"maxRuns":1}"#.utf8))
        await source.enqueue(.workout, [first], more: true)
        await source.enqueue(.workout, [second])
        await source.failOnce(.workout, at: 1)
        let engine = HealthSyncEngine(database: db, source: source)
        #expect(await engine.sync().failed == [.workout])
        #expect(try await db.workout(id: first.id)?.activity == .downhillSkiing)
        #expect(try await db.workout(id: second.id)?.activity == .custom)
        #expect(await engine.sync().failed.isEmpty)
        #expect(try await db.workout(id: second.id)?.activity == .downhillSkiing)
        #expect(await source.requests[.workout] == [2, 0, 1, 2, 1])
    }
}
