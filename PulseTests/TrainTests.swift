import Foundation
import PulseCore
import PulseDevices
import PulseMetrics
import PulseServices
import PulseStore
import Testing
@testable import Pulse

/// Positions handed in by a test instead of GPS.
private struct ScriptedLocations: WorkoutLocationSource {
    let events: [WorkoutLocationEvent]
    func events(for activity: ActivityType) -> AsyncStream<WorkoutLocationEvent> {
        AsyncStream { continuation in
            for event in events { continuation.yield(event) }
            // Stays open like the real one.
        }
    }
}

private final class Clock { var now = Date(timeIntervalSince1970: 1_766_650_000) }

@MainActor private struct Harness {
    let clock = Clock()
    let database: PulseDatabase
    let directory: URL

    init() throws {
        directory = FileManager.default.temporaryDirectory.appending(path: "train-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        database = try PulseDatabase(url: directory.appending(path: "test.sqlite"))
    }

    /// A fresh object graph over the same file, as after a relaunch.
    func controller(_ events: [WorkoutLocationEvent] = [], preferences: Preferences? = nil) throws -> WorkoutController {
        let preferences = try preferences ?? Preferences(defaults: try #require(UserDefaults(suiteName: "train-tests-\(UUID().uuidString)")))
        return WorkoutController(database: database, live: LiveMonitor(provider: SimulatedWearableProvider(scenario: .steady, seed: 3)),
                                 history: HistoryStore(database: database, now: { [clock] in clock.now }),
                                 health: HealthController(database: database, preferences: preferences, isDemo: true),
                                 preferences: preferences, locations: ScriptedLocations(events: events))
    }

    func points(_ count: Int, from start: Date, step: TimeInterval = 5) -> [RoutePoint] {
        // 15 m north every 5 s: 3 m/s.
        (0..<count).map { RoutePoint(timestamp: start.addingTimeInterval(Double($0) * step), latitude: 48 + Double($0) * 15 / 111_195, longitude: 11, altitude: 500, horizontalAccuracy: 5, speed: 3) }
    }
}

@MainActor private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<200 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
    return condition()
}

@MainActor @Suite struct ExtremeNumberTests {
    @Test func `odd numbers from a file are shown as nothing instead of ending the app`() {
        let start = Date(timeIntervalSince1970: 1_766_650_000)
        let workout = Workout(activity: .outdoorRun, start: start, end: start.addingTimeInterval(3600), timeZoneIdentifier: "UTC", origin: .imported, sourceID: SourceID("file"), distanceMeters: 1e-300)
        #expect(workout.averageRate == nil)
        let formatter = MetricFormatter()
        for value in [1e300, .infinity, .nan, -1] {
            #expect(formatter.pace(secondsPerMeter: value).value == "–")
            _ = MetricFormatter.clock(value)
        }
        #expect(formatter.pace(secondsPerMeter: 0.3).value == "5:00")
    }
}

@MainActor @Suite(.serialized) struct TrainControllerTests {
    @Test func `leaving a data set saves the workout and stops writing to it`() async throws {
        let harness = try Harness()
        let first = try harness.controller()
        await first.start(.indoorRun)
        await first.suspend()
        let stored = try await harness.database.activeSession()
        #expect(stored != nil)
        first.rename("Too late")
        await first.persist()
        #expect(try await harness.database.activeSession() == stored)

        let second = try harness.controller()
        await second.restore()
        #expect(second.session?.activity == .indoorRun)
    }

    @Test func `a run records distance, survives a relaunch and is stored with its route`() async throws {
        let harness = try Harness()
        let points = harness.points(41, from: harness.clock.now)
        let first = try harness.controller(points.map(WorkoutLocationEvent.point))
        await first.start(.outdoorRun)
        harness.clock.now.addTimeInterval(200)
        #expect(await eventually { first.session?.track.samples.count == 41 })
        #expect(first.locationStatus == .tracking)
        first.pause()
        await first.persist()
        let recorded = try #require(first.session)

        let second = try harness.controller()
        harness.clock.now.addTimeInterval(60)
        await second.restore()
        #expect(second.session?.track == recorded.track)
        #expect(second.session?.isPaused == true)
        #expect(second.unfinished == nil)

        var draft = try #require(second.makeDraft())
        #expect(second.isActive, "Reviewing must not end the workout")
        draft.workout.perceivedExertion = 6
        try await second.save(draft)
        #expect(!second.isActive)
        #expect(try await harness.database.activeSession() == nil)
        let stored = try #require(try await harness.database.workout(id: recorded.id))
        #expect(abs((stored.distanceMeters ?? 0) - 600) < 5)
        #expect(stored.perceivedExertion == 6)
        #expect(stored.activeDuration == 200)
        #expect(try await harness.database.route(for: recorded.id).count == 41)
    }

    @Test func `a workout left behind asks, and can be finished at its last activity`() async throws {
        let harness = try Harness()
        let first = try harness.controller()
        await first.start(.hiit)
        harness.clock.now.addTimeInterval(900)
        first.pause()
        first.resume()
        await first.persist()

        harness.clock.now.addTimeInterval(9 * 3600)
        let second = try harness.controller()
        await second.restore()
        #expect(second.session == nil)
        #expect(second.unfinished != nil)
        #expect(second.draftFromUnfinished()?.workout.elapsedDuration == 900)
        // Starting another one must not overwrite it.
        let waiting = try await harness.database.activeSession()
        await second.start(.yoga)
        #expect(second.session == nil && second.isOccupied)
        #expect(try await harness.database.activeSession() == waiting)
        try await second.discard()
        #expect(second.unfinished == nil)
        #expect(try await harness.database.activeSession() == nil)
    }

    @Test func `discarding leaves nothing, even with a save on its way`() async throws {
        let harness = try Harness()
        let controller = try harness.controller()
        await controller.start(.yoga)
        controller.rename("Evening")
        try await controller.discard()
        try await Task.sleep(for: .milliseconds(100))
        #expect(try await harness.database.activeSession() == nil)
        #expect(!controller.isActive)
    }

    @Test func `saving and discarding at once ends the workout one way`() async throws {
        let harness = try Harness()
        let controller = try harness.controller()
        await controller.start(.yoga)
        harness.clock.now.addTimeInterval(600)
        let draft = try #require(controller.makeDraft())
        let saving = Task { try await controller.save(draft) }
        await Task.yield()
        await #expect(throws: WorkoutController.EndError.busy) { try await controller.discard() }
        await #expect(throws: WorkoutController.EndError.busy) { try await controller.save(draft) }
        try await saving.value
        #expect(!controller.isOccupied)
        #expect(try await harness.database.workout(id: draft.id) != nil)

        // A review left over from the last workout must not end the next one.
        await controller.start(.hiit)
        await #expect(throws: WorkoutController.EndError.notCurrent) { try await controller.save(draft) }
        #expect(controller.session?.activity == .hiit)
        #expect(try await harness.database.activeSession() != nil)
        try await controller.discard()
    }

    @Test func `a saved workout that does not open is never overwritten`() async throws {
        let harness = try Harness()
        let unreadable = Data("from a newer version".utf8)
        try await harness.database.saveActiveSession(unreadable)
        let controller = try harness.controller()
        await controller.restore()
        #expect(controller.isUnreadable && controller.isOccupied && !controller.isActive)
        await controller.start(.yoga)
        await controller.persist()
        #expect(!controller.isActive)
        #expect(try await harness.database.activeSession() == unreadable)

        // Trying again helps once it can be read.
        let other = try Harness(), first = try other.controller()
        await first.start(.walk)
        await first.persist()
        try await harness.database.saveActiveSession(try await other.database.activeSession())
        await controller.restore()
        #expect(controller.session?.activity == .walk && !controller.isUnreadable)
        try await controller.discard()

        try await harness.database.saveActiveSession(unreadable)
        await controller.restore()
        try await controller.discard()
        #expect(!controller.isOccupied)
        #expect(try await harness.database.activeSession() == nil)
    }

    @Test func `completing a set starts the rest, and the last load comes back next time`() async throws {
        let harness = try Harness()
        let exercise = try #require(try await harness.database.exercises().first)
        let controller = try harness.controller()
        await controller.start(.strength)
        await controller.addExercises([exercise.id])
        let set = try #require(controller.session?.strength.nextSetID)
        controller.editStrength { $0.setWeight(62.5, for: set); $0.setReps(6, for: set) }
        controller.completeSet(set)
        #expect(controller.session?.rest != nil)
        controller.adjustRest(by: 15)
        #expect(controller.session?.rest?.remaining(at: harness.clock.now) == 135)
        controller.skipRest()
        #expect(controller.session?.rest == nil)
        try await controller.save(try #require(controller.makeDraft()))

        harness.clock.now.addTimeInterval(3 * 86_400)
        let next = try harness.controller()
        await next.start(.strength)
        await next.addExercises([exercise.id])
        let planned = try #require(next.session?.strength.items.first?.sets.first)
        #expect(planned.weightKilograms == 62.5)
        #expect(planned.reps == 6)
        #expect(!planned.isCompleted)
        try await next.discard()
    }

    @Test func `the Lock Screen shows only the kind and the time unless values are allowed`() async throws {
        let harness = try Harness()
        let preferences = Preferences(defaults: try #require(UserDefaults(suiteName: "train-tests-\(UUID().uuidString)")))
        let controller = try harness.controller(harness.points(21, from: harness.clock.now).map(WorkoutLocationEvent.point), preferences: preferences)
        await controller.start(.outdoorRun, title: "Clinic and back")
        harness.clock.now.addTimeInterval(100)
        #expect(await eventually { (controller.session?.track.distance ?? 0) > 250 })
        let session = try #require(controller.session)
        #expect(controller.activityState(at: harness.clock.now).detail == nil)
        #expect(controller.lockScreenTitle(session) == ActivityType.outdoorRun.title)
        preferences.showsHealthOnLockScreen = true
        #expect(controller.activityState(at: harness.clock.now).detail != nil)
        #expect(controller.lockScreenTitle(session) == "Clinic and back")
        try await controller.discard()
    }

    @Test func `the training guide never guesses what is left`() {
        let load = TrainingLoad(acute: 40, chronic: 40, targetLower: 40.2, targetUpper: 60)
        #expect(load.guide(strain: nil) == "Today's guide is a strain of 40 to 60")
        #expect(load.guide(strain: 10) == "About 31 more strain reaches today's guide")
        #expect(load.guide(strain: 50) == "You have reached today's guide")
        #expect(load.guide(strain: 61).hasPrefix("You are past"))
    }

    @Test func `the rest alert names nothing unless values are allowed`() {
        #expect(RestNotifier.body(nextUp: "Bench Press, 80 kg", showsValues: true) == "Next: Bench Press, 80 kg")
        #expect(!RestNotifier.body(nextUp: "Bench Press, 80 kg", showsValues: false).contains("Bench"))
        #expect(RestNotifier.body(nextUp: nil, showsValues: true) == RestNotifier.body(nextUp: nil, showsValues: false))
    }

    @Test func `without location the workout still runs`() async throws {
        let harness = try Harness()
        let controller = try harness.controller([.status(.denied)])
        await controller.start(.walk)
        #expect(await eventually { controller.locationStatus == .denied })
        harness.clock.now.addTimeInterval(300)
        let draft = try #require(controller.makeDraft())
        #expect(draft.workout.activeDuration == 300)
        #expect(draft.workout.distanceMeters == nil)
        try await controller.discard()
    }
}

@MainActor struct TrainEditingTests {
    private func set(_ exercise: String, _ workout: UUID, _ weight: Double, _ reps: Int, at date: Date, order: Int = 0) -> ExerciseSet {
        ExerciseSet(workoutID: workout, exerciseID: exercise, exerciseOrder: 0, setOrder: order, reps: reps, weightKilograms: weight, completedAt: date)
    }

    @Test func `trimming a run measures the remaining route again`() async throws {
        let harness = try Harness()
        let start = harness.clock.now
        let route = harness.points(41, from: start)
        let original = Workout(activity: .outdoorRun, start: start, end: start.addingTimeInterval(200), timeZoneIdentifier: "UTC",
                               pauses: [DateInterval(start: start.addingTimeInterval(150), duration: 30)], origin: .tracked, sourceID: .derived, distanceMeters: 600)
        try await harness.database.save(workout: original)
        try await harness.database.append(route: route, to: original.id)
        var trimmed = original
        trimmed.end = start.addingTimeInterval(100)
        let stored = try await WorkoutEdit(workout: trimmed, original: original, log: StrengthLog()).save(to: harness.database, priority: SourcePriority())
        #expect(abs((stored.distanceMeters ?? 0) - 300) < 3)
        #expect(stored.pauses.isEmpty)
        // Where the user was after the new end is gone, not only hidden.
        #expect(try await harness.database.route(for: original.id) == Array(route[...20]))
        #expect(stored.activeDuration == 100)
    }

    @Test func `trimming away every position also removes what was measured from them`() async throws {
        let harness = try Harness()
        let start = harness.clock.now
        let original = Workout(activity: .outdoorRun, start: start, end: start.addingTimeInterval(1000), timeZoneIdentifier: "UTC", origin: .tracked,
                               sourceID: .derived, distanceMeters: 600, elevationGainMeters: 12)
        try await harness.database.save(workout: original)
        try await harness.database.append(route: harness.points(41, from: start), to: original.id)
        var trimmed = original
        trimmed.start = start.addingTimeInterval(500)
        let typed = try await WorkoutEdit(workout: trimmed, original: original, log: StrengthLog(), isDistanceTyped: true).save(to: harness.database, priority: SourcePriority())
        #expect(typed.distanceMeters == 600 && typed.elevationGainMeters == nil)

        try await harness.database.append(route: harness.points(41, from: start), to: original.id)
        let stored = try await WorkoutEdit(workout: trimmed, original: original, log: StrengthLog()).save(to: harness.database, priority: SourcePriority())
        #expect(stored.distanceMeters == nil && stored.elevationGainMeters == nil)
        #expect(try await harness.database.route(for: original.id).isEmpty)
    }

    @Test func `sets of a manual entry count as done when the workout ended`() {
        let end = Date(timeIntervalSince1970: 1_766_650_000)
        let workout = Workout(activity: .strength, start: end.addingTimeInterval(-3600), end: end, timeZoneIdentifier: "UTC", origin: .manual, sourceID: .manual)
        let log = StrengthLog(items: [.init(exerciseID: "a", sets: [.init(weightKilograms: 50, reps: 5), .init(weightKilograms: 50, reps: 5)])])
        let sets = WorkoutEdit(workout: workout, original: nil, log: log).sets
        #expect(sets.count == 2)
        #expect(sets.allSatisfy { $0.completedAt == end })
    }

    @Test func `a best is compared with what stood before the workout`() async throws {
        let harness = try Harness()
        let day = harness.clock.now, exercise = try #require(try await harness.database.exercises().first).id
        let old = Workout(activity: .strength, start: day, end: day.addingTimeInterval(60), timeZoneIdentifier: "UTC", origin: .tracked, sourceID: .derived)
        try await harness.database.save(workout: old)
        try await harness.database.save(sets: [set(exercise, old.id, 80, 5, at: day)], for: old.id)
        let new = UUID(), later = day.addingTimeInterval(86_400)
        let sets = [set(exercise, new, 82.5, 5, at: later), set(exercise, new, 85, 5, at: later.addingTimeInterval(200), order: 1)]
        let bests = await WorkoutAnalysis.bests(for: sets, workoutID: new, database: harness.database)
        #expect(bests.count == 1)
        #expect(bests.first?.record.value == 85)
        #expect(bests.first?.before == 80)
        // The first time ever is a starting point, not a best.
        #expect(await WorkoutAnalysis.bests(for: [set("never-done", new, 40, 5, at: later)], workoutID: new, database: harness.database).isEmpty)
    }

    @Test func `the standing record is the highest of each kind`() {
        let day = Date(timeIntervalSince1970: 1_766_650_000), a = UUID(), b = UUID()
        let sets = [set("x", a, 100, 3, at: day), set("x", a, 60, 12, at: day.addingTimeInterval(1), order: 1), set("x", b, 105, 1, at: day.addingTimeInterval(9_000))]
        let current = RecordBook.current(StrengthMath.personalRecords(sets: sets))
        #expect(current.count == 4)
        #expect(current.first { $0.kind == .heaviestLoad }?.value == 105)
        #expect(current.first { $0.kind == .mostReps(weightKilograms: 60) }?.value == 12)
        #expect(current.first { $0.kind == .sessionVolume }?.workoutID == a)
    }

    @Test func `history is found by exercise name and grouped by month`() {
        func workout(_ activity: ActivityType, _ date: String, notes: String? = nil) throws -> Workout {
            let start = try Date(date, strategy: .iso8601)
            return Workout(activity: activity, start: start, end: start.addingTimeInterval(1800), timeZoneIdentifier: "UTC", origin: .manual, sourceID: .manual, notes: notes)
        }
        do {
            let lift = try workout(.strength, "2026-11-30T10:00:00Z"), run = try workout(.outdoorRun, "2026-12-01T10:00:00Z", notes: "Windy café loop")
            let archive = WorkoutArchive(workouts: [lift, run], sets: [set("bench", lift.id, 80, 5, at: lift.end)],
                                         exercises: [Exercise(id: "bench", name: "Bench Press", primaryMuscles: [.chest], equipment: .barbell)])
            #expect(archive.months(query: "", activity: nil).map(\.entries.count) == [1, 1])
            #expect(archive.months(query: "bench pr", activity: nil).flatMap(\.entries).map(\.id) == [lift.id])
            #expect(archive.months(query: "CAFE", activity: nil).flatMap(\.entries).map(\.id) == [run.id])
            #expect(archive.months(query: "", activity: .strength).flatMap(\.entries).map(\.id) == [lift.id])
        } catch { Issue.record(error) }
    }
}

@MainActor struct TrainFormattingTests {
    @Test(arguments: [("82,5", "de_DE", 82.5), ("82.5", "en_US", 82.5), ("82.5", "de_DE", 82.5), (" 7 ", "en_US", 7)])
    func `typed numbers follow the keyboard`(text: String, locale: String, expected: Double) {
        #expect(NumberField.number(from: text, locale: Locale(identifier: locale)) == expected)
    }

    @Test func `half-typed numbers are not values`() { #expect(NumberField.number(from: "", locale: Locale(identifier: "en_US")) == nil) }

    @Test func `loads have no padding zeros`() {
        let formatter = MetricFormatter(units: .metric, weight: .kilograms)
        #expect(formatter.lifted(60).value == "60")
        #expect(formatter.set(weight: 100, reps: 5) == "100 kg × 5")
        #expect(formatter.set(weight: nil, reps: 12) == "12 reps")
        #expect(MetricFormatter(units: .imperial, weight: .pounds).lifted(WeightUnit.pounds.kilograms(shown: 135)).joined == "135 lb")
    }

    @Test func `cycling is shown as speed`() {
        let formatter = MetricFormatter(units: .metric, weight: .kilograms)
        #expect(formatter.rate(secondsPerMeter: 0.1, for: .cycling).unit == "km/h")
        #expect(formatter.rate(secondsPerMeter: 0.3, for: .outdoorRun).joined == "5:00 /km")
    }

    @Test func `a thinned route keeps its ends`() {
        let points = (0..<1_000).map { RoutePoint(timestamp: Date(timeIntervalSince1970: Double($0)), latitude: 48, longitude: 11 + Double($0) / 10_000, horizontalAccuracy: 5) }
        let thinned = RouteGeometry.thinned(points, to: 100)
        #expect(thinned.count == 100)
        #expect(thinned.first == points.first)
        #expect(thinned.last == points.last)
        #expect(RouteGeometry.thinned(Array(points.prefix(5)), to: 100).count == 5)
    }

    @Test func `a rest that ran out is not shown on the Lock Screen`() {
        let now = Date(timeIntervalSince1970: 1_766_650_000)
        let state = WorkoutActivityAttributes.ContentState(timerStart: now, restStartedAt: now, restEndsAt: now.addingTimeInterval(60))
        #expect(state.rest(at: now.addingTimeInterval(30)) == now...now.addingTimeInterval(60))
        #expect(state.rest(at: now.addingTimeInterval(61)) == nil)
    }
}

@MainActor @Suite(.serialized) struct SportTests {
    @Test func `every activity goes to Apple Health and back`() {
        for activity in ActivityType.allCases where activity != .custom && activity != .padel {
            #expect(activity.healthActivity != .other, "\(activity)")
        }
        #expect(ActivityType.downhillSkiing.healthDistance == .distanceDownhillSnowSports)
    }

    @Test func `every activity but the custom one is offered once, and can be found`() {
        let offered = ActivityType.groups.flatMap(\.activities)
        #expect(Set(offered).count == offered.count)
        #expect(Set(offered).union([.custom]) == Set(ActivityType.allCases))
        #expect(ActivityType.allCases.filter { $0.matches("ski") }.contains(.downhillSkiing))
        #expect(ActivityType.allCases.filter { $0.matches("SNOW") }.contains(.snowboarding))
    }

    @Test func `a ski session counts runs, not the way up`() async throws {
        let harness = try Harness()
        let start = harness.clock.now
        var session = TrainStage.ski(from: start, to: start.addingTimeInterval(5_400))
        session.finish(at: start.addingTimeInterval(5_400))
        let workout = try #require(session.workout(sourceID: .derived))
        let runs = try #require(workout[.runs])
        #expect((6...8).contains(runs))
        #expect(workout.elevationGainMeters == nil)
        // Every run falls 340 m.
        #expect(try #require(workout[.elevationLoss]) <= runs * 345)
        #expect(try #require(workout[.liftTime]) > 2_000)
        #expect(try #require(workout.distanceMeters) < session.track.distance)
    }

    @Test func `pauses split the time in which steps count`() {
        let start = Date(timeIntervalSince1970: 1_766_650_000)
        func pause(_ from: Double, _ to: Double) -> DateInterval { DateInterval(start: start + from, end: start + to) }
        var workout = Workout(activity: .outdoorRun, start: start, end: start + 1_000, timeZoneIdentifier: "UTC", origin: .tracked, sourceID: .derived)
        workout.pauses = [pause(600, 700), pause(100, 200)]
        #expect(workout.activeIntervals == [pause(0, 100), pause(200, 600), pause(700, 1_000)])
        workout.add(.init(steps: 2_000))
        #expect(workout[.averageCadence] == 150)
    }

    @Test func `a result says what happened to the files`() {
        let id = UUID()
        var tally = WorkoutFileImport.Tally()
        tally.add(.added(id))
        #expect(tally.notice.title == "Workout added" && tally.notice.workoutID == id)
        tally.add(.unchanged(UUID()))
        tally.unreadable = [.damaged]
        #expect(tally.notice.workoutID == nil)
        #expect(tally.notice.text == "1 added.\n1 already in Pulse.\n1 file could not be read.")
        var failed = WorkoutFileImport.Tally()
        failed.unreadable = [.noWorkout]
        #expect(failed.notice.text == WorkoutFileError.noWorkout.text)
    }

    @Test func `a file from another app is read, stored and removed from the inbox`() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "files-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let services = try AppServices(isDemo: false, directory: directory, preferences: Preferences(defaults: try #require(UserDefaults(suiteName: "files-\(UUID().uuidString)"))))
        let inbox = URL.documentsDirectory.appending(path: "Inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let url = inbox.appending(path: "\(UUID().uuidString).gpx")
        let points = (0..<120).map { """
            <trkpt lat="\(48 + Double($0) * 0.0002)" lon="11"><ele>500</ele><time>\((Date(timeIntervalSince1970: 1_766_000_000) + Double($0) * 5).formatted(.iso8601))</time></trkpt>
            """ }.joined()
        try Data("<gpx creator=\"Garmin Connect\"><trk><type>running</type><trkseg>\(points)</trkseg></trk></gpx>".utf8).write(to: url)
        let files = WorkoutFileImport()
        await files.run([url], services: services)
        let notice = try #require(files.notice)
        #expect(notice.title == "Workout added")
        #expect(!FileManager.default.fileExists(atPath: url.path()))
        let stored = try #require(try await services.database.workouts(in: DateInterval(start: .distantPast, end: .distantFuture)).first)
        #expect(stored.id == notice.workoutID && stored.activity == .outdoorRun)
        // The file has no distance of its own; its route does.
        #expect(try #require(stored.distanceMeters) > 2_000)
        await services.stop()
    }

    @Test func `a file waits for Train`() {
        let router = Router()
        router.sheet = .settings
        router.open(file: URL(filePath: "/tmp/run.fit"))
        #expect(router.tab == .train && router.sheet == nil && router.files.count == 1)
    }
}
