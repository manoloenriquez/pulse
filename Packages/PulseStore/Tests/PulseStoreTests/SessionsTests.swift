import Foundation
import PulseCore
import PulseStore
import Testing

private func segment(
    _ id: String, _ start: Double, _ end: Double, _ stage: SleepStage,
    _ source: SourceID = .manual
) -> SleepSegment {
    .init(
        externalID: id, stage: stage, start: epoch.addingTimeInterval(start * 60), end: epoch.addingTimeInterval(end * 60),
        sourceID: source, timeZoneIdentifier: "UTC")
}

@Test func rebuildAndEdit() async throws {
    let db = try PulseDatabase.inMemory()
    let raw = [
        segment("bed", 600, 650, .inBed), segment("bed2", 640, 680, .inBed), segment("a", 605, 620, .deep),
        segment("b", 620, 665, .rem),
    ]
    try await db.importSleep(segments: raw)
    let original = try #require(try await db.sleepSessions(in: window).first)
    #expect(
        original.isNap && original.hasInBedTimes && original.interval.duration == 4800 && original.asleepDuration == 3600)
    try await db.importSleep(segments: [], deleting: ["b"])
    var edited = try #require(try await db.sleepSessions(in: window).first)
    #expect(edited.id == original.id && edited.asleepDuration == 900)
    edited.isUserEdited = true
    edited.isNap = false
    try await db.upsert(sleep: edited)
    try await db.importSleep(segments: raw)
    #expect(try await db.sleepSessions(in: window) == [edited])
}

@Test func stagedSourceAndUserWin() async throws {
    let db = try PulseDatabase.inMemory()
    let watch = SourceID("watch")
    try await db.importSleep(segments: [
        segment("manual", 0, 300, .asleepUnspecified), segment("watch", 1, 299, .deep, watch),
    ])
    #expect(try await db.sleepSessions(endingIn: window, priority: .init()).map(\.sourceID) == [watch])
    let edited = SleepSession(
        start: epoch, end: epoch.addingTimeInterval(7200), origin: .manual, sourceID: .manual,
        timeZoneIdentifier: "UTC", isUserEdited: true)
    try await db.upsert(sleep: edited)
    #expect(try await db.sleepSessions(endingIn: window, priority: .init()) == [edited])
    #expect(try await db.sleepIntervals(overlapping: window) == [edited.interval])
}

@Test func splitAtDeletedBridge() async throws {
    let db = try PulseDatabase.inMemory()
    try await db.importSleep(segments: [
        segment("a", 0, 30, .core), segment("b", 90, 100, .awake), segment("c", 160, 180, .deep),
    ])
    #expect(try await db.sleepSessions(in: window).count == 1)
    try await db.importSleep(segments: [], deleting: ["b"])
    #expect(try await db.sleepSessions(in: window).count == 2)
}

@Test func midnightDSTAndTravel() async throws {
    let db = try PulseDatabase.inMemory()
    let ny = try #require(TimeZone(identifier: "America/New_York"))
    let tokyo = try #require(TimeZone(identifier: "Asia/Tokyo"))
    let start = try Date("2024-03-10T04:00:00Z", strategy: .iso8601)
    let end = try Date("2024-03-10T12:00:00Z", strategy: .iso8601)
    try await db.recordTimeZone(ny, at: start)
    try await db.recordTimeZone(tokyo, at: try Date("2024-03-11T12:00:00Z", strategy: .iso8601))
    try await db.upsert(
        sleep: .init(start: start, end: end, origin: .manual, sourceID: .manual, timeZoneIdentifier: ny.identifier))
    let clock = try await db.timeZoneTimeline()
    let wake = try #require(LocalDay("2024-03-10"))
    #expect(clock.interval(for: wake).duration == 23 * 3600)
    #expect(try await db.sleepSessions(endingIn: clock.interval(for: wake)).count == 1)
    #expect(try await db.dirtyDays().map(\.day) == [wake - 1, wake])
    let travel = try Date("2024-03-11T14:00:00Z", strategy: .iso8601)
    try await db.upsert(
        sleep: .init(
            start: travel, end: travel.addingTimeInterval(3 * 3600), origin: .manual,
            sourceID: .manual, timeZoneIdentifier: tokyo.identifier))
    #expect(try await db.dirtyDays().map(\.day) == [wake - 1, wake, wake + 1, wake + 2])
}

@Test func workoutsSetsAndExportEcho() async throws {
    let db = try PulseDatabase.inMemory()
    func workout(_ origin: WorkoutOrigin, _ offset: Double, _ external: String?) -> Workout {
        Workout(
            activity: origin == .tracked ? .outdoorRun : .indoorRun, start: epoch.addingTimeInterval(offset),
            end: epoch.addingTimeInterval(offset + 1000), timeZoneIdentifier: "UTC", origin: origin, sourceID: .manual,
            externalID: external, exportedHealthKitID: origin == .tracked ? "echo" : nil,
            importedActivity: origin == .imported ? .indoorRun : nil)
    }
    let tracked = workout(.tracked, 0, nil)
    let duplicate = workout(.imported, 300, "other")
    let echo = workout(.imported, 5000, "echo")
    try await db.save(workout: tracked)
    try await db.commitImport(.init(key: "workouts", anchor: Data(), workouts: [duplicate, echo]))
    #expect(try await db.workout(id: echo.id) == nil)
    #expect(try await db.workouts(in: window) == [tracked])
    for item in [tracked, duplicate] {
        try await db.save(
            sets: [
                .init(workoutID: item.id, exerciseID: "bench-press", exerciseOrder: 0, setOrder: 0, completedAt: item.start),
                .init(workoutID: item.id, exerciseID: "bench-press", exerciseOrder: 0, setOrder: 1),
            ], for: item.id)
    }
    #expect(try await db.sets(in: window).map(\.workoutID) == [tracked.id])
    #expect(try await db.allCompletedSets(exerciseID: "bench-press").count == 1)
    try await db.deleteWorkout(id: tracked.id)
    #expect(try await db.workouts(in: window) == [duplicate])
    #expect(try await db.sets(for: tracked.id).isEmpty)
}

@Test func stagePrecedenceAndBedBounds() async throws {
    let db = try PulseDatabase.inMemory()
    try await db.importSleep(segments: [
        segment("bed", 10, 100, .inBed), segment("sleep", 0, 105, .asleepUnspecified),
        segment("deep", 20, 45, .deep), segment("awake", 30, 35, .awake),
    ])
    let value = try #require(try await db.sleepSessions(in: window).first)
    #expect(value.start == epoch.addingTimeInterval(600))
    #expect(value.interval.duration == 90 * 60)
    let duration = try #require(value.asleepDuration)
    #expect(duration == 5100.0)
    #expect(value.duration(of: .deep) == 20 * 60)
    #expect(zip(value.stages, value.stages.dropFirst()).allSatisfy { $0.end <= $1.start })
}

@Test func explicitSleepOrderBeatsStages() async throws {
    let db = try PulseDatabase.inMemory()
    let start = Date(timeIntervalSince1970: 1_780_000_000)
    let watch = DataSource(id: SourceID("w"), kind: .appleWatch, name: "Watch")
    let garmin = DataSource(id: SourceID("g"), kind: .garmin, name: "Garmin")
    for source in [watch, garmin] { try await db.upsert(source: source) }
    func segment(_ id: String, _ stage: SleepStage, _ source: DataSource) -> SleepSegment {
        SleepSegment(
            externalID: id, stage: stage, start: start, end: start.addingTimeInterval(20_000), sourceID: source.id,
            timeZoneIdentifier: "GMT")
    }
    try await db.importSleep(segments: [segment("a", .deep, watch), segment("b", .asleepUnspecified, garmin)])
    let span = DateInterval(start: start, duration: 30_000)
    #expect(try await db.sleepSessions(endingIn: span, priority: SourcePriority()).map(\.sourceID) == [watch.id])
    let preferred = SourcePriority(sleepOrder: [.garmin])
    #expect(try await db.sleepSessions(endingIn: span, priority: preferred).map(\.sourceID) == [garmin.id])
}

@Test func importOnlyRebuildsNearbyNights() async throws {
    let db = try PulseDatabase.inMemory()
    let start = Date(timeIntervalSince1970: 1_780_000_000)
    let span = DateInterval(start: start.addingTimeInterval(-1), duration: 11 * 86_400)
    func night(_ index: Int, _ part: String, _ offset: Double, _ length: Double) -> SleepSegment {
        let begin = start.addingTimeInterval(Double(index) * 86_400 + offset)
        return SleepSegment(
            externalID: "\(index)\(part)", stage: .core, start: begin, end: begin.addingTimeInterval(length),
            sourceID: SourceID("s"), timeZoneIdentifier: "GMT")
    }
    try await db.importSleep(segments: (0..<10).map { night($0, "a", 0, 10_000) })
    // A later page continues night 4 and must extend it without touching the others.
    try await db.importSleep(segments: [night(4, "b", 10_000, 5_000)])
    let sessions = try await db.sleepSessions(in: span)
    #expect(sessions.count == 10)
    #expect(sessions.filter { $0.interval.duration == 15_000 }.count == 1)
    try await db.importSleep(segments: [], deleting: ["4a", "4b"])
    #expect(try await db.sleepSessions(in: span).count == 9)
}

@Test func importingAgainKeepsWhatTheUserWrote() async throws {
    let db = try PulseDatabase.inMemory()
    var imported = Workout(
        activity: .indoorRun, start: epoch, end: epoch.addingTimeInterval(1800), timeZoneIdentifier: "UTC",
        origin: .imported, sourceID: .healthKitMerged, distanceMeters: 5000, externalID: "hk")
    try await db.commitImport(.init(key: "workouts", anchor: Data([1]), workouts: [imported]))
    var edited = imported
    edited.title = "Treadmill"
    edited.notes = "Felt easy"
    edited.perceivedExertion = 3
    try await db.save(workout: edited)

    imported.distanceMeters = 5100
    try await db.commitImport(.init(key: "workouts", anchor: Data([2]), workouts: [imported]))
    let stored = try #require(try await db.workout(id: imported.id))
    #expect(stored.title == "Treadmill")
    #expect(stored.notes == "Felt easy")
    #expect(stored.perceivedExertion == 3)
    #expect(stored.distanceMeters == 5100)
}

@Test func savingARunningWorkoutDisturbsNoOtherScreen() async throws {
    let db = try PulseDatabase.inMemory()
    var events = db.changes().makeAsyncIterator()
    try await db.saveActiveSession(Data([1]))
    try await db.setCheckpoint("later", data: Data([1]))
    #expect(await events.next() == [.settings])
}

@Test func aWorkoutIsStoredWholeOrNotAtAll() async throws {
    let db = try PulseDatabase.inMemory()
    let workout = Workout(
        activity: .outdoorRun, start: epoch, end: epoch.addingTimeInterval(1000), timeZoneIdentifier: "UTC", origin: .tracked,
        sourceID: .derived)
    func point(_ offset: Double) -> RoutePoint {
        RoutePoint(timestamp: epoch.addingTimeInterval(offset), latitude: 1, longitude: 1, horizontalAccuracy: 5)
    }
    try await db.saveActiveSession(Data([1]))
    let stray = ExerciseSet(workoutID: UUID(), exerciseID: "bench-press", exerciseOrder: 0, setOrder: 0)
    await #expect(throws: StoreError.invalidData) {
        try await db.save(workout: workout, sets: [stray], route: [point(1)], endsActiveSession: true)
    }
    #expect(try await db.workout(id: workout.id) == nil)
    #expect(try await db.activeSession() == Data([1]))

    try await db.save(workout: workout, sets: [], route: [point(1), point(2)], endsActiveSession: true)
    #expect(try await db.activeSession() == nil)
    #expect(try await db.route(for: workout.id).count == 2)
    // Nil keeps the route, a route replaces it.
    try await db.save(workout: workout, sets: [], route: nil)
    #expect(try await db.route(for: workout.id).count == 2)
    try await db.save(workout: workout, sets: [], route: [point(2)])
    #expect(try await db.route(for: workout.id) == [point(2)])

    try await db.markExported(workout.id, as: "health")
    #expect(try await db.workout(id: workout.id)?.exportedHealthKitID == "health")
    // Saving an older copy keeps the mark, taking it away does not.
    try await db.save(workout: workout, sets: [], route: nil)
    #expect(try await db.workout(id: workout.id)?.exportedHealthKitID == "health")
    try await db.markExported(workout.id, as: nil)
    #expect(try await db.workout(id: workout.id)?.exportedHealthKitID == nil)
    try await db.deleteWorkout(id: workout.id)
    try await db.markExported(workout.id, as: "health")
    #expect(try await db.workout(id: workout.id) == nil)
}

/// Two watches report one run. It counts once, from the longer record, and a source that is off never hides another.
@Test func oneWorkoutFromTwoImportsCountsOnce() async throws {
    let db = try PulseDatabase.inMemory()
    func run(_ source: String, _ start: Double, _ length: Double) -> Workout {
        Workout(
            activity: .outdoorRun, start: epoch.addingTimeInterval(start), end: epoch.addingTimeInterval(start + length),
            timeZoneIdentifier: "UTC", origin: .imported, sourceID: SourceID(source), externalID: "\(source)\(start)", importedActivity: .outdoorRun)
    }
    let garmin = run("garmin", 0, 3600), watch = run("watch", 30, 3500), later = run("watch", 9000, 1000)
    try await db.commitImport(.init(key: "workouts", anchor: Data(), workouts: [garmin, watch, later]))
    let day = DateInterval(start: epoch.addingTimeInterval(-100), duration: 86_400)
    #expect(try await db.workouts(in: day) == [garmin, later])
    #expect(try await db.countedWorkouts(in: day) == [garmin, later])
    try await db.setSetting(.sourcePriority, SourcePriority(disabled: [SourceID("garmin")]))
    #expect(try await db.workouts(in: day) == [watch, later])
    #expect(try await db.countedWorkouts(in: day) == [watch, later])
    try await db.setSetting(.sourcePriority, SourcePriority(disabled: [SourceID("watch")]))
    #expect(try await db.workouts(in: day) == [garmin, later], "Switching a source off deletes nothing")
    #expect(try await db.countedWorkouts(in: day) == [garmin])
}

/// B is the same run as the tracked one and hides behind it. C only overlaps B, so it is a run of its own.
@Test func aHiddenImportHidesNothing() async throws {
    let db = try PulseDatabase.inMemory()
    func run(_ source: String, _ start: Double, _ end: Double, _ origin: WorkoutOrigin = .imported) -> Workout {
        Workout(
            activity: .outdoorRun, start: epoch.addingTimeInterval(start), end: epoch.addingTimeInterval(end),
            timeZoneIdentifier: "UTC", origin: origin, sourceID: SourceID(source), externalID: origin == .imported ? source : nil,
            importedActivity: origin == .imported ? .outdoorRun : nil)
    }
    let tracked = run("pulse", 0, 1000, .tracked), b = run("b", 200, 1400), c = run("c", 900, 1500)
    try await db.commitImport(.init(key: "workouts", anchor: Data(), workouts: [b, c]))
    #expect(try await db.workouts(in: window) == [b])
    try await db.save(workout: tracked)
    #expect(try await db.workouts(in: window) == [tracked, c])
}

/// Two records of one run lie on different days. Changing one changes what counts on the day of the other.
@Test func aDuplicateAcrossTheStartOfADayMarksBothDays() async throws {
    let db = try PulseDatabase.inMemory()
    try await db.recordTimeZone(.gmt, at: .distantPast)
    let day = try #require(LocalDay("2026-06-10")), dawn = day.start(in: .gmt).addingTimeInterval(4 * 3600)
    func run(_ source: String, _ start: Double, _ origin: WorkoutOrigin) -> Workout {
        Workout(
            activity: .outdoorRun, start: dawn.addingTimeInterval(start), end: dawn.addingTimeInterval(3000),
            timeZoneIdentifier: "GMT", origin: origin, sourceID: SourceID(source), externalID: origin == .imported ? source : nil,
            importedActivity: origin == .imported ? .outdoorRun : nil)
    }
    func settle() async throws {
        for entry in try await db.dirtyDays() { try await db.commit(summary: DailySummary(day: entry.day), generation: entry.generation) }
    }
    let imported = run("watch", -600, .imported), tracked = run("pulse", 60, .tracked)
    try await db.commitImport(.init(key: "a", anchor: Data(), workouts: [imported]))
    try await settle()
    try await db.save(workout: tracked)
    #expect(try await db.dirtyDays().map(\.day) == [day - 1, day])
    try await settle()
    try await db.deleteWorkout(id: tracked.id)
    #expect(try await db.dirtyDays().map(\.day) == [day - 1, day])
    try await db.save(workout: tracked)
    try await settle()
    // Moved away from the other one.
    var moved = tracked
    moved.start = dawn.addingTimeInterval(20_000)
    moved.end = dawn.addingTimeInterval(23_000)
    try await db.save(workout: moved)
    #expect(try await db.dirtyDays().map(\.day) == [day - 1, day])
    try await db.save(workout: tracked)
    try await settle()
    try await db.commitImport(.init(key: "a", anchor: Data(), deletedExternalIDs: ["watch"]))
    #expect(try await db.dirtyDays().map(\.day) == [day - 1, day])
}

/// An editor that was open during the export knows nothing about it.
@Test func savingAnOlderCopyKeepsTheExport() async throws {
    let db = try PulseDatabase.inMemory()
    var workout = Workout(
        activity: .yoga, start: epoch, end: epoch.addingTimeInterval(1000), timeZoneIdentifier: "UTC", origin: .tracked, sourceID: .derived)
    try await db.save(workout: workout)
    try await db.markExported(workout.id, as: "health")
    workout.title = "Evening"
    try await db.save(workout: workout, sets: [], route: nil)
    let stored = try #require(try await db.workout(id: workout.id))
    #expect(stored.title == "Evening" && stored.exportedHealthKitID == "health")
    let echo = Workout(
        activity: .yoga, start: epoch, end: epoch.addingTimeInterval(1000), timeZoneIdentifier: "UTC", origin: .imported,
        sourceID: SourceID("x"), externalID: "health")
    try await db.commitImport(.init(key: "a", anchor: Data(), workouts: [echo]))
    #expect(try await db.workout(id: echo.id) == nil)
}

@Test func aSourceThatIsOffHidesNoNightAndAddsNoSets() async throws {
    let db = try PulseDatabase.inMemory()
    try await db.importSleep(segments: [segment("watch", 0, 400, .deep, SourceID("watch"))])
    let manual = SleepSession(
        start: epoch, end: epoch.addingTimeInterval(7200), origin: .manual, sourceID: .manual, timeZoneIdentifier: "UTC", isUserEdited: true)
    try await db.upsert(sleep: manual)
    let lifted = Workout(
        activity: .strength, start: epoch, end: epoch.addingTimeInterval(1000), timeZoneIdentifier: "UTC", origin: .manual, sourceID: .manual)
    try await db.save(
        workout: lifted,
        sets: [.init(workoutID: lifted.id, exerciseID: "bench-press", exerciseOrder: 0, setOrder: 0, completedAt: epoch)], route: nil)
    #expect(try await db.sleepSessions(endingIn: window, priority: .init()) == [manual])
    #expect(try await db.countedSets(in: window).count == 1)

    let priority = SourcePriority(disabled: [.manual])
    try await db.setSetting(.sourcePriority, priority)
    #expect(try await db.sleepSessions(endingIn: window, priority: priority).map(\.sourceID) == [SourceID("watch")])
    #expect(try await db.countedSets(in: window).isEmpty)
    #expect(try await db.sets(in: window).count == 1, "The history still shows them")
}
