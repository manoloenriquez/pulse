import Foundation
import HealthKit
import PulseCore
import PulseStore
import Synchronization
import Testing
@testable import Pulse

/// A watch that runs a workout, as the iPhone sees it. The link itself exists only between real devices.
private final class FakeWatch: MirroredWorkout {
    struct Seen { var state = HKWorkoutSessionState.running, sent: [WatchMessage] = [] }
    let activity: ActivityType
    let startDate: Date?
    private let seen = Mutex(Seen())

    init(_ activity: ActivityType, start: Date = .now) {
        self.activity = activity
        startDate = start
    }

    var activityType: HKWorkoutActivityType { activity.healthActivity }
    var state: HKWorkoutSessionState { seen.withLock { $0.state } }
    var sent: [WatchMessage] { seen.withLock { $0.sent } }
    func pause() { seen.withLock { $0.state = .paused } }
    func resume() { seen.withLock { $0.state = .running } }
    func stopActivity(with date: Date?) { seen.withLock { $0.state = .stopped } }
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
        await link.handle(.mirrored(watch))
        try #require(link.joinedID == services.workouts.session?.id)
        return watch
    }

    func stored() async throws -> [Workout] { try await services.database.workouts(in: DateInterval(start: .now.addingTimeInterval(-86_400), duration: 2 * 86_400)) }
}

@MainActor private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<150 where !condition() { try? await Task.sleep(for: .milliseconds(20)) }
    return condition()
}

@MainActor @Suite(.serialized) struct WatchLinkTests {
    @Test func `a workout started here also starts on the watch, which then belongs to it`() async throws {
        let phone = try await Phone()
        let watch = try await phone.join()
        #expect(await eventually { phone.startsSeen().count == 1 })
        #expect(phone.startsSeen() == [.init(activity: .running, location: .indoor)])
        #expect(await eventually { watch.sent == [.joined(.indoorRun)] })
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
        _ = try await phone.join()
        await phone.link.handle(.messages([.readings([.init(date: .now, bpm: 141)])]))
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
        await phone.link.handle(.state(.paused, .now))
        #expect(phone.services.workouts.session?.isPaused == true)

        // Continued on the watch.
        watch.resume()
        await phone.link.handle(.state(.running, .now))
        #expect(phone.services.workouts.session?.isRunning == true)
        #expect(watch.state == .running)
        #expect(phone.services.workouts.session?.pauses.count == 1)
        await phone.services.stop()
    }

    @Test func `ending on the watch stores the workout, and only the watch puts it into Apple Health`() async throws {
        let phone = try await Phone()
        _ = try await phone.join()
        try await Task.sleep(for: .seconds(1.1))
        await phone.link.handle(.state(.stopped, .now))
        #expect(phone.services.workouts.session == nil)
        #expect(try await phone.stored().map(\.exportedHealthKitID) == [WatchLink.pendingExport])
        // Saved while the watch was locked, so without an identifier.
        await phone.link.handle(.messages([.saved(nil)]))
        #expect(try await phone.stored().map(\.exportedHealthKitID) == [WatchLink.pendingExport])
        await phone.services.stop()
    }

    @Test func `the identifier of the copy in Apple Health is kept`() async throws {
        let phone = try await Phone()
        _ = try await phone.join()
        try await Task.sleep(for: .seconds(1.1))
        await phone.link.handle(.state(.stopped, .now))
        let id = UUID()
        await phone.link.handle(.messages([.saved(id)]))
        #expect(try await phone.stored().map(\.exportedHealthKitID) == [id.uuidString])
        await phone.link.handle(.state(.ended, .now))
        #expect(phone.link.recording == nil)
        await phone.services.stop()
    }

    @Test func `a workout the watch could not save is left for the iPhone to save`() async throws {
        let phone = try await Phone()
        _ = try await phone.join()
        try await Task.sleep(for: .seconds(1.1))
        await phone.link.handle(.state(.stopped, .now))
        await phone.link.handle(.messages([.notSaved]))
        let workouts = try await phone.stored()
        #expect(workouts.count == 1)
        #expect(workouts.first?.exportedHealthKitID == nil)
        await phone.services.stop()
    }

    @Test func `ending or discarding here does the same on the watch`() async throws {
        let phone = try await Phone()
        let first = try await phone.join()
        try await Task.sleep(for: .seconds(1.1))
        try await phone.services.workouts.save(try #require(phone.services.workouts.makeDraft()))
        #expect(first.state == .stopped)
        await phone.link.handle(.state(.stopped, .now))
        await phone.link.handle(.state(.ended, .now))

        let second = try await phone.join()
        try await phone.services.workouts.discard()
        #expect(await eventually { second.sent.last == .discard })
        await phone.link.handle(.state(.stopped, .now))
        #expect(try await phone.stored().count == 1)
        await phone.services.stop()
    }

    @Test func `a workout started on the watch is shown here but not recorded twice`() async throws {
        let phone = try await Phone()
        let start = Date.now.addingTimeInterval(-60)
        await phone.link.handle(.mirrored(FakeWatch(.outdoorRun, start: start)))
        #expect(phone.link.recording == .init(activity: .outdoorRun, start: start, timerStart: start))
        #expect(phone.link.joinedID == nil)
        await phone.link.handle(.messages([.recording(.trailRun, start: start)]))
        #expect(phone.link.recording?.activity == .trailRun)
        await phone.link.handle(.state(.stopped, .now))
        #expect(phone.link.recording == nil)
        #expect(try await phone.stored().isEmpty)
        await phone.services.stop()
    }

    @Test func `a different activity on the watch is not taken for the one here`() async throws {
        let phone = try await Phone()
        await phone.services.workouts.start(.strength)
        await phone.link.handle(.mirrored(FakeWatch(.outdoorRun)))
        #expect(phone.link.joinedID == nil)
        await phone.link.handle(.state(.stopped, .now))
        #expect(phone.services.workouts.session != nil)
        await phone.services.stop()
    }

    @Test func `a lost connection ends nothing, and the watch is taken back`() async throws {
        let phone = try await Phone()
        _ = try await phone.join()
        await phone.link.handle(.disconnected)
        #expect(phone.services.workouts.session?.isRunning == true)
        #expect(phone.link.joinedID == nil)
        await phone.link.handle(.mirrored(FakeWatch(.indoorRun)))
        #expect(phone.link.joinedID == phone.services.workouts.session?.id)
        await phone.services.stop()
    }
}
