import Foundation
import PulseCore
import PulseStore
import Synchronization
import Testing
@testable import PulseServices

struct HealthWorkoutTests {
    @Test func stableImportPausesRouteAndEnergy() async throws {
        let db = try PulseDatabase.inMemory()
        let source = HealthFixture([.workout])
        let engine = HealthSyncEngine(database: db, source: source)
        var details = HealthWorkout(activity: .outdoorRun)
        let pause = healthDate.addingTimeInterval(20)
        details.events = [.pause(pause), .pause(pause), .resume(pause.addingTimeInterval(10))]
        details.activeEnergyKilocalories = 7
        details.distanceMeters = 150
        details.maximumHeartRate = 144
        details.averageHeartRate = 130
        details.elevationGainMeters = 3
        let item = record(.workout(details), zone: "Asia/Manila")
        let echo = record(.workout(details), source: HealthSource(bundle: "app.pulse", name: "Pulse"))
        await source.enqueue(.workout, [item, echo])
        _ = await engine.sync()
        await source.enqueue(.workout, [item])
        _ = await engine.sync()
        let imported = try #require(try await db.workout(id: item.id))
        #expect(imported.externalID == item.id.uuidString)
        #expect(imported.origin == .imported)
        #expect(imported.activeDuration == 50)
        #expect(imported.timeZoneIdentifier == "Asia/Manila")
        #expect(imported.activeEnergyKilocalories == 7)
        #expect(imported.distanceMeters == 150)
        #expect(imported.averageHeartRate == 130 && imported.maximumHeartRate == 144)
        #expect(imported.elevationGainMeters == 3)
        #expect(try await db.quantities(kind: .activeEnergy, in: healthWindow).isEmpty)
        #expect(try await db.workouts(in: healthWindow).count == 1)
        #expect(try await db.route(for: item.id).count == 1)
        await source.enqueue(.workout, deleted: [item.id])
        _ = await engine.sync()
        #expect(try await db.workout(id: item.id) == nil)
        #expect(try await db.route(for: item.id).isEmpty)
    }

    @Test func optionalRouteFailureAndProtectedDataRetry() async throws {
        let db = try PulseDatabase.inMemory()
        let source = HealthFixture([.workout])
        let first = record(.workout(HealthWorkout(activity: .walk)))
        let second = record(.workout(HealthWorkout(activity: .cycling)))
        await source.enqueue(.workout, [first])
        await source.failRoute(.invalidPage)
        let engine = HealthSyncEngine(database: db, source: source)
        let report = await engine.sync()
        #expect(report.routeFailures == 1 && report.failed.isEmpty)
        #expect(try await db.workout(id: first.id) != nil)
        await source.enqueue(.workout, [second])
        await source.failRoute(.locked)
        let locked = await engine.sync()
        #expect(locked.locked && locked.failed.isEmpty)
        #expect(try await db.workout(id: second.id) != nil)
        await source.failRoute(nil)
        _ = await HealthSyncEngine(database: db, source: source).sync()
        #expect(try await db.route(for: second.id).count == 1)
    }

    @Test func aWorkoutRecordedInPulseIsExported() async throws {
        let db = try PulseDatabase.inMemory()
        let source = HealthFixture([.workout])
        await source.allowSharing()
        var session = WorkoutSession(activity: .indoorRun, start: healthDate, timeZoneIdentifier: "GMT")
        session.finish(at: healthDate.addingTimeInterval(600))
        let workout = try #require(session.workout(sourceID: .derived))
        try await db.save(workout: workout)
        try await HealthSyncEngine(database: db, source: source).export(workout, enabled: true, isDemo: false)
        #expect(await source.exports == [workout.id])
    }

    @Test func guardsExportAndSkipsReturnedUUID() async throws {
        let db = try PulseDatabase.inMemory()
        let source = HealthFixture([.workout])
        let engine = HealthSyncEngine(database: db, source: source)
        let workout = Workout(activity: .walk, start: healthDate, end: healthDate.addingTimeInterval(60),
                              timeZoneIdentifier: "GMT", origin: .tracked, sourceID: .manual)
        try await db.save(workout: workout)
        try await engine.export(workout, enabled: true, isDemo: false)
        await source.allowSharing()
        try await engine.export(workout, enabled: false, isDemo: false)
        try await engine.export(workout, enabled: true, isDemo: true)
        var simulated = workout
        simulated.sourceID = SourceID("simulation")
        try await db.upsert(source: DataSource(id: simulated.sourceID, kind: .simulated, name: "Demo"))
        try await db.save(workout: simulated)
        try await engine.export(simulated, enabled: true, isDemo: false)
        var imported = workout
        imported.origin = .imported
        try await db.save(workout: imported)
        try await engine.export(imported, enabled: true, isDemo: false)
        #expect(await source.exports.isEmpty)
        try await db.save(workout: workout)
        try await engine.export(workout, enabled: true, isDemo: false)
        try await engine.export(workout, enabled: true, isDemo: false)
        #expect(await source.exports == [workout.id])
        #expect(try await db.workout(id: workout.id)?.exportedHealthKitID == workout.id.uuidString)

        let echo = HealthRecord(id: workout.id, start: workout.start, end: workout.end, source: watch,
                                value: .workout(HealthWorkout(activity: .walk)))
        await source.enqueue(.workout, [echo])
        _ = await engine.sync()
        #expect(try await db.workout(id: workout.id)?.origin == .tracked)
        #expect(await source.routes.isEmpty)
    }

    @Test func onlyPositionsInsideTheWorkoutAreExported() async throws {
        let db = try PulseDatabase.inMemory()
        let source = HealthFixture([.workout])
        await source.allowSharing()
        let workout = Workout(activity: .walk, start: healthDate, end: healthDate.addingTimeInterval(60),
                              timeZoneIdentifier: "GMT", origin: .tracked, sourceID: .derived)
        let route = [-10.0, 0, 30, 60, 90].map { RoutePoint(timestamp: healthDate.addingTimeInterval($0), latitude: 1, longitude: 1, horizontalAccuracy: 5) }
        try await db.save(workout: workout, sets: [], route: route)
        try await HealthSyncEngine(database: db, source: source).export(workout, enabled: true, isDemo: false)
        #expect(await source.exportedRoute == Array(route[1...3]))
    }

    /// Everything that writes must have ended before data is deleted or replaced.
    @Test func stoppingWaitsForAnExport() async throws {
        let db = try PulseDatabase.inMemory()
        let source = HealthFixture([.workout])
        await source.allowSharing()
        await source.holdSave()
        let engine = HealthSyncEngine(database: db, source: source)
        let workout = Workout(activity: .walk, start: healthDate, end: healthDate.addingTimeInterval(60),
                              timeZoneIdentifier: "GMT", origin: .tracked, sourceID: .derived)
        try await db.save(workout: workout)
        let export = Task { try await engine.export(workout, enabled: true, isDemo: false) }
        while await source.exports.isEmpty { try await Task.sleep(for: .milliseconds(5)) }
        let isStopped = Mutex(false)
        let stop = Task { await engine.stop(); isStopped.withLock { $0 = true } }
        try await Task.sleep(for: .milliseconds(50))
        #expect(!isStopped.withLock { $0 })
        await source.release()
        await stop.value
        // It is in Apple Health, so that is remembered even though the export was cancelled.
        #expect(try await db.workout(id: workout.id)?.exportedHealthKitID == workout.id.uuidString)
        try await export.value
    }
}
