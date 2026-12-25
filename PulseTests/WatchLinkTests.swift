import Foundation
import HealthKit
import PulseCore
import PulseStore
import Synchronization
import Testing
@testable import Pulse

/// A watch that runs a workout, as the iPhone sees it. The link itself exists only between real devices.
private final class FakeWatch: MirroredWorkout {
    struct Seen { var state = HKWorkoutSessionState.running, sent: [WatchMessage] = [], stop: Date? }
    let activity: ActivityType
    let startDate: Date?
    private let seen = Mutex(Seen())

    init(_ activity: ActivityType, start: Date = .now) {
        self.activity = activity
        startDate = start
    }

    var state: HKWorkoutSessionState { seen.withLock { $0.state } }
    var sent: [WatchMessage] { seen.withLock { $0.sent } }
    func pause() { seen.withLock { $0.state = .paused } }
    func resume() { seen.withLock { $0.state = .running } }
    var stop: Date? { seen.withLock { $0.stop } }
    func stopActivity(with date: Date?) { seen.withLock { ($0.state, $0.stop) = (.stopped, date) } }
    /// The commands reached the watch, but the session here has not followed yet.
    func lag(at state: HKWorkoutSessionState) { seen.withLock { $0.state = state } }
    func send(_ data: Data) async throws { seen.withLock { $0.sent.append(contentsOf: [WatchMessage(data)].compactMap(\.self)) } }
}

@MainActor private final class Phone {
    let services: AppServices
    let link: WatchLink

    init(usesAppleWatch: Bool = true) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let preferences = Preferences(defaults: try #require(UserDefaults(suiteName: "watch-\(UUID().uuidString)")))
        preferences.usesAppleWatch = usesAppleWatch
        services = try AppServices(isDemo: false, directory: directory, preferences: preferences)
        try await services.start { _ in }
        let starts = Mutex<[Start]>([])
        link = WatchLink { _, configuration in
            let start = Start(activity: configuration.activityType, location: configuration.locationType)
            starts.withLock { $0.append(start) }
        }
        startsSeen = { starts.withLock { $0 } }
        link.attach(services)
        await link.handle(.availability(true))
    }

    struct Start: Equatable { let activity: HKWorkoutActivityType, location: HKWorkoutSessionLocationType }
    let startsSeen: () -> [Start]

    /// Started here and taken up by the watch.
    func join(_ activity: ActivityType = .indoorRun) async throws -> FakeWatch {
        await services.workouts.start(activity)
        let watch = FakeWatch(activity)
        await connect(watch)
        try #require(link.joinedID == services.workouts.session?.id)
        return watch
    }

    /// The watch opens a link and says what it is doing.
    func connect(_ watch: FakeWatch, isRequested: Bool = true, isPaused: Bool = false, workoutID: UUID? = nil) async {
        await link.handle(.mirrored(watch))
        let start = watch.startDate ?? .now
        await tell(watch, .recording(.init(activity: watch.activity, start: start, elapsed: Date.now.timeIntervalSince(start),
                                           isPaused: isPaused, isRequested: isRequested, workoutID: workoutID)))
    }

    func tell(_ watch: FakeWatch, _ message: WatchMessage) async { await link.handle(.messages([message], watch)) }

    /// The session changes on the watch, or follows what was asked for here.
    func change(_ watch: FakeWatch, to state: HKWorkoutSessionState, at date: Date = .now) async {
        watch.lag(at: state)
        await link.handle(.state(state, date, watch))
    }

    func finish() async throws { try await services.workouts.save(#require(services.workouts.makeDraft())) }

    func stored() async throws -> [Workout] { try await services.database.workouts(in: DateInterval(start: .now.addingTimeInterval(-86_400), duration: 2 * 86_400)) }
}

/// The database keeps milliseconds.
private func isSameMoment(_ a: Date?, _ b: Date?) -> Bool {
    guard let a, let b else { return false }
    return abs(a.timeIntervalSince(b)) < 0.01
}

@MainActor private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<150 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
    return condition()
}

@MainActor @Suite(.serialized) struct WatchLinkTests {
    @Test func `a workout started here also starts on the watch, which then belongs to it`() async throws {
        let phone = try await Phone()
        let watch = try await phone.join()
        let id = try #require(phone.services.workouts.session?.id)
        #expect(await eventually { phone.startsSeen().count == 1 })
        #expect(phone.startsSeen() == [.init(activity: .running, location: .indoor)])
        #expect(await eventually { watch.sent == [.joined(.indoorRun, workoutID: id)] })
        await phone.services.stop()
    }

    @Test func `the watch stays off when the user does not want it, or it cannot run the activity`() async throws {
        let off = try await Phone(usesAppleWatch: false)
        await off.services.workouts.start(.indoorRun)
        let swim = try await Phone()
        await swim.services.workouts.start(.swimming)
        try await Task.sleep(for: .milliseconds(100))
        #expect(off.startsSeen().isEmpty)
        #expect(swim.startsSeen().isEmpty)
        await off.services.stop()
        await swim.services.stop()
    }

    @Test func `heart rate from the watch is live and stored`() async throws {
        let phone = try await Phone()
        let watch = try await phone.join()
        await phone.tell(watch, .readings([.init(date: .now, bpm: 141)]))
        #expect(await eventually { phone.services.live.heartRate == 141 })
        for _ in 0..<150 {
            if try await phone.services.database.latestHeartRate() != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(try await phone.services.database.latestHeartRate()?.sourceID == WatchLink.device.sourceID)
        await phone.services.stop()
    }

    @Test func `a pause on either side reaches the other once`() async throws {
        let phone = try await Phone()
        let watch = try await phone.join()
        phone.services.workouts.pause()
        #expect(watch.state == .paused)
        await phone.change(watch, to: .paused)
        #expect(phone.services.workouts.session?.isPaused == true)

        // Continued on the watch.
        await phone.change(watch, to: .running)
        #expect(phone.services.workouts.session?.isRunning == true)
        #expect(watch.state == .running)
        #expect(phone.services.workouts.session?.pauses.count == 1)
        await phone.services.stop()
    }

    @Test func `a quick pause and continuation leave both running`() async throws {
        let phone = try await Phone()
        let watch = try await phone.join()
        phone.services.workouts.pause()
        watch.lag(at: .running)
        phone.services.workouts.resume()
        // Only now does the watch report the pause.
        await phone.change(watch, to: .paused)
        #expect(watch.state == .running)
        #expect(phone.services.workouts.session?.isRunning == true)
        await phone.change(watch, to: .running)
        #expect(phone.services.workouts.session?.isRunning == true)
        // The wish is fulfilled, so the watch can pause again.
        await phone.change(watch, to: .paused)
        #expect(phone.services.workouts.session?.isPaused == true)
        await phone.services.stop()
    }

    @Test func `a pause made while the watch was away is applied when it returns`() async throws {
        let phone = try await Phone()
        let watch = try await phone.join()
        let id = try #require(phone.services.workouts.session?.id)
        await phone.link.handle(.disconnected(watch))
        phone.services.workouts.pause()
        let back = FakeWatch(.indoorRun)
        await phone.connect(back, workoutID: id)
        #expect(phone.link.joinedID == id)
        #expect(back.state == .paused)
        #expect(phone.services.workouts.session?.isPaused == true)
        await phone.services.stop()
    }

    @Test func `ending on the watch stores the workout, and only the watch puts it into Apple Health`() async throws {
        let phone = try await Phone()
        let watch = try await phone.join()
        let id = try #require(phone.services.workouts.session?.id)
        try await Task.sleep(for: .seconds(1.1))
        await phone.change(watch, to: .stopped)
        #expect(phone.services.workouts.session == nil)
        #expect(phone.services.workouts.endedElsewhere == id)
        #expect(try await phone.stored().map(\.exportedHealthKitID) == [SharedWorkout.unknownCopy])
        // Saved while the watch was locked, so without an identifier.
        await phone.tell(watch, .saved(nil, workoutID: id))
        #expect(try await phone.stored().map(\.exportedHealthKitID) == [SharedWorkout.unknownCopy])
        await phone.services.stop()
    }

    @Test func `what was typed while the watch ended the workout is added to it`() async throws {
        let phone = try await Phone()
        let watch = try await phone.join()
        try await Task.sleep(for: .seconds(1.1))
        var draft = try #require(phone.services.workouts.makeDraft())
        await phone.change(watch, to: .stopped)
        let copy = UUID()
        await phone.tell(watch, .saved(copy, workoutID: draft.id))
        let end = try #require(try await phone.stored().first?.end)
        draft.workout.notes = "Windy"
        draft.workout.end = end.addingTimeInterval(600)
        try await phone.services.workouts.save(draft)
        let stored = try await phone.stored()
        #expect(stored.map(\.notes) == ["Windy"])
        #expect(stored.map(\.end) == [end])
        #expect(stored.map(\.exportedHealthKitID) == [copy.uuidString])
        try await phone.services.workouts.discard(draft.id)
        #expect(try await phone.stored().isEmpty)
        await phone.services.stop()
    }

    @Test func `the identifier of the copy in Apple Health is kept, also if it comes first`() async throws {
        let phone = try await Phone()
        for isEarly in [false, true] {
            let watch = try await phone.join()
            let id = try #require(phone.services.workouts.session?.id), copy = UUID()
            try await Task.sleep(for: .seconds(1.1))
            if isEarly { await phone.tell(watch, .saved(copy, workoutID: id)) }
            await phone.change(watch, to: .stopped)
            if !isEarly { await phone.tell(watch, .saved(copy, workoutID: id)) }
            #expect(try await phone.services.database.workout(id: id)?.exportedHealthKitID == copy.uuidString)
            await phone.change(watch, to: .ended)
            #expect(phone.link.recording == nil)
        }
        await phone.services.stop()
    }

    @Test func `a copy saved late belongs to its own workout, not to the next one`() async throws {
        let phone = try await Phone()
        let first = try await phone.join()
        let firstID = try #require(phone.services.workouts.session?.id)
        try await Task.sleep(for: .seconds(1.1))
        await phone.change(first, to: .stopped)
        await phone.change(first, to: .ended)

        let second = try await phone.join()
        let secondID = try #require(phone.services.workouts.session?.id), copy = UUID()
        await phone.tell(first, .saved(copy, workoutID: firstID))
        // Nor does the end of the old session end the new workout.
        await phone.link.handle(.state(.stopped, .now, first))
        await phone.link.handle(.disconnected(first))
        #expect(phone.services.workouts.session?.id == secondID)
        #expect(phone.link.joinedID == secondID)
        try await Task.sleep(for: .seconds(1.1))
        await phone.change(second, to: .stopped)
        #expect(try await phone.services.database.workout(id: firstID)?.exportedHealthKitID == copy.uuidString)
        #expect(try await phone.services.database.workout(id: secondID)?.exportedHealthKitID == SharedWorkout.unknownCopy)
        await phone.services.stop()
    }

    @Test func `a workout the watch could not save is left for the iPhone to save`() async throws {
        let phone = try await Phone()
        let watch = try await phone.join()
        let id = try #require(phone.services.workouts.session?.id)
        try await Task.sleep(for: .seconds(1.1))
        await phone.change(watch, to: .stopped)
        await phone.tell(watch, .notSaved(workoutID: id))
        let workouts = try await phone.stored()
        #expect(workouts.count == 1)
        #expect(workouts.first?.exportedHealthKitID == nil)
        await phone.services.stop()
    }

    @Test func `ending or discarding here does the same on the watch`() async throws {
        let phone = try await Phone()
        let first = try await phone.join()
        try await Task.sleep(for: .seconds(1.1))
        try await phone.finish()
        #expect(first.state == .stopped)
        #expect(isSameMoment(try await phone.stored().first?.end, first.stop))
        await phone.change(first, to: .stopped)
        await phone.change(first, to: .ended)

        let second = try await phone.join()
        try await phone.services.workouts.discard()
        #expect(await eventually { second.sent.last == .discard })
        await phone.change(second, to: .stopped)
        #expect(try await phone.stored().count == 1)
        await phone.services.stop()
    }

    @Test func `a workout started while the last one closes waits for the watch`() async throws {
        let phone = try await Phone()
        let first = try await phone.join()
        try await Task.sleep(for: .seconds(1.1))
        try await phone.finish()
        await phone.services.workouts.start(.indoorRun)
        let id = try #require(phone.services.workouts.session?.id)
        // The old session is not taken for the new workout, whatever it still says.
        await phone.tell(first, .recording(.init(activity: .indoorRun, start: .now, elapsed: 0, isRequested: true)))
        #expect(phone.link.joinedID == nil)
        await phone.change(first, to: .stopped)
        #expect(phone.services.workouts.session?.id == id)
        #expect(phone.startsSeen().count == 1)
        await phone.change(first, to: .ended)
        #expect(await eventually { phone.startsSeen().count == 2 })
        let second = FakeWatch(.indoorRun)
        await phone.connect(second)
        #expect(phone.link.joinedID == id)
        await phone.services.stop()
    }

    @Test(arguments: [true, false]) func `a workout that ended before the watch joined is dropped there`(isDiscarded: Bool) async throws {
        let phone = try await Phone()
        let watch = FakeWatch(.indoorRun)
        await phone.services.workouts.start(.indoorRun)
        try await Task.sleep(for: .seconds(1.1))
        if isDiscarded { try await phone.services.workouts.discard() } else { try await phone.finish() }
        await phone.connect(watch)
        #expect(await eventually { watch.sent == [.discard] })
        #expect(phone.link.recording == nil)
        // The iPhone saves it to Apple Health itself.
        #expect(try await phone.stored().map(\.exportedHealthKitID) == (isDiscarded ? [] : [nil]))
        await phone.services.stop()
    }

    @Test func `a workout that ended while the watch was away ends there at the same time`() async throws {
        let phone = try await Phone()
        let watch = try await phone.join()
        let id = try #require(phone.services.workouts.session?.id)
        try await Task.sleep(for: .seconds(1.1))
        await phone.link.handle(.disconnected(watch))
        try await phone.finish()
        let back = FakeWatch(.indoorRun)
        await phone.connect(back, workoutID: id)
        #expect(back.state == .stopped)
        #expect(isSameMoment(try await phone.stored().first?.end, back.stop))
        await phone.services.stop()
    }

    @Test func `a workout started on the watch is shown here but not recorded twice`() async throws {
        let phone = try await Phone()
        let start = Date.now.addingTimeInterval(-60), now = Date.now
        let watch = FakeWatch(.trailRun, start: start)
        await phone.link.handle(.mirrored(watch))
        #expect(phone.link.recording == nil)
        // Paused for twenty seconds before the link opened.
        await phone.tell(watch, .recording(.init(activity: .trailRun, start: start, elapsed: 40, date: now)))
        #expect(phone.link.recording == .init(activity: .trailRun, start: start, timerStart: now.addingTimeInterval(-40)))
        #expect(phone.link.joinedID == nil)
        await phone.change(watch, to: .stopped)
        #expect(phone.link.recording == nil)
        #expect(try await phone.stored().isEmpty)
        await phone.services.stop()
    }

    @Test func `a workout the user began on the watch is never ended by an old one here`() async throws {
        let phone = try await Phone()
        await phone.services.workouts.start(.indoorRun)
        try await Task.sleep(for: .seconds(1.1))
        try await phone.finish()
        let watch = FakeWatch(.indoorRun)
        await phone.connect(watch, isRequested: false)
        #expect(phone.link.recording?.activity == .indoorRun)
        #expect(watch.state == .running)
        #expect(watch.sent.isEmpty)
        await phone.services.stop()
    }

    @Test func `a different activity on the watch is not taken for the one here`() async throws {
        let phone = try await Phone()
        await phone.services.workouts.start(.strength)
        let watch = FakeWatch(.outdoorRun)
        await phone.connect(watch, isRequested: false)
        #expect(phone.link.joinedID == nil)
        await phone.change(watch, to: .stopped)
        #expect(phone.services.workouts.session != nil)
        await phone.services.stop()
    }

    @Test func `a lost connection ends nothing, and the watch is taken back`() async throws {
        let phone = try await Phone()
        let watch = try await phone.join()
        let id = phone.services.workouts.session?.id
        await phone.link.handle(.disconnected(watch))
        #expect(phone.services.workouts.session?.isRunning == true)
        #expect(phone.link.joinedID == nil)
        await phone.connect(FakeWatch(.indoorRun), workoutID: id)
        #expect(phone.link.joinedID == id)
        await phone.services.stop()
    }

    @Test func `an end that arrives while the data is closed is not lost`() async throws {
        let phone = try await Phone()
        let watch = try await phone.join()
        let id = try #require(phone.services.workouts.session?.id)
        try await Task.sleep(for: .seconds(1.1))
        phone.link.attach(nil)
        let end = Date.now
        await phone.change(watch, to: .stopped, at: end)
        #expect(phone.services.workouts.session != nil)
        phone.link.attach(phone.services)
        #expect(await eventually { phone.services.workouts.session == nil })
        let stored = try #require(try await phone.services.database.workout(id: id))
        #expect(isSameMoment(stored.end, end))
        await phone.services.stop()
    }

    @Test func `the demo does not hear from the watch`() async throws {
        let phone = try await Phone()
        phone.link.attach(nil)
        let watch = FakeWatch(.indoorRun)
        await phone.services.workouts.start(.indoorRun)
        await phone.connect(watch)
        #expect(phone.link.joinedID == nil)
        #expect(phone.startsSeen().isEmpty)
        await phone.services.stop()
    }
}
