import Foundation
import PulseCore
import PulseDevices
import PulseServices
import PulseStore
import Testing
import UserNotifications
@testable import Pulse

@MainActor @Suite(.serialized) struct AppServicesTests {
    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "services-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func preferences() throws -> Preferences { Preferences(defaults: try #require(UserDefaults(suiteName: "services-\(UUID().uuidString)"))) }

    /// Two Bluetooth managers must never exist side by side, so a replaced graph has to disappear completely.
    @Test func `a replaced graph is released`() async throws {
        let directory = try folder()
        weak var graph: AppServices?
        weak var provider: BluetoothWearableProvider?
        do {
            let services = try AppServices(isDemo: false, directory: directory, preferences: preferences())
            try await services.start { _ in }
            graph = services
            provider = (services.provider as? LinkedWearableProvider)?.base as? BluetoothWearableProvider
            #expect(provider != nil)
            await services.stop()
        }
        for _ in 0..<100 where graph != nil || provider != nil { try await Task.sleep(for: .milliseconds(20)) }
        #expect(graph == nil)
        #expect(provider == nil)
    }

    @Test func `deleting everything also ends a running workout`() async throws {
        let directory = try folder()
        let services = try AppServices(isDemo: false, directory: directory, preferences: preferences())
        try await services.start { _ in }
        await services.workouts.start(.indoorRun)
        try await services.deleteEverything()
        services.workouts.rename("Late")
        await services.workouts.persist()
        try? await services.coordinator.refresh()
        #expect(try await services.database.activeSession() == nil)
        #expect(try await services.database.dirtyDays().isEmpty)
    }

    @Test func `trimming ends with the graph, and the newest choice counts`() async throws {
        let services = try AppServices(isDemo: false, directory: folder(), preferences: preferences())
        try await services.start { _ in }
        let source = SourceID("strap"), old = Date.now.addingTimeInterval(-30 * 86_400)
        try await services.database.upsert(source: DataSource(id: source, kind: .bluetoothHeartRate, name: "Strap"))
        func record() async throws {
            _ = try await services.database.insert(heartRate: [HeartRateSample(timestamp: old, bpm: 60, sourceID: source, origin: .liveBluetooth)])
        }
        func isKept() async throws -> Bool { try await services.database.latestHeartRate() != nil }
        try await record()
        // The user changes their mind while the first choice is being carried out.
        let first = Task { try await services.trim(olderThan: 7) }
        await Task.yield()
        try await services.trim(olderThan: nil)
        await #expect(throws: CancellationError.self) { try await first.value }
        #expect(try await isKept())

        let replaced = Task { try await services.trim(olderThan: 7) }
        await Task.yield()
        try await services.trim(olderThan: 90)
        await #expect(throws: CancellationError.self) { try await replaced.value }
        #expect(try await isKept())
        try await services.trim(olderThan: 7)
        #expect(try await !isKept())

        try await record()
        await services.stop()
        // Ignored, like everything that arrives after the graph was replaced.
        try await services.trim(olderThan: 7)
        #expect(try await isKept())
    }

    /// The demo file cannot be deleted. The mark has to stay, so that the next attempt completes the job.
    @Test func `a deletion that fails halfway is not forgotten`() throws {
        let directory = try folder(), demo = directory.appending(path: AppServices.fileName(isDemo: true))
        #expect(throws: Never.self) { try AppServices.deleteDemo(in: directory) }
        for suffix in ["", "-wal", "-shm", "-journal"] { try Data([1]).write(to: URL(filePath: demo.path + suffix)) }
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: directory.path)
        #expect(throws: (any Error).self) { try AppServices.deleteDemo(in: directory) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        try AppServices.deleteDemo(in: directory)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    @Test func `turning Apple Health off also turns off saving to it`() async throws {
        let preferences = try preferences()
        let services = try AppServices(isDemo: false, directory: folder(), preferences: preferences)
        preferences.usesHealthKit = true
        preferences.exportsWorkouts = true
        preferences.exportsSince = .now
        await services.health.disconnect()
        #expect(!preferences.usesHealthKit && !preferences.exportsWorkouts && preferences.exportsSince == nil)
    }

    /// The app was closed while it deleted everything. The next launch completes that before it shows anything.
    @Test func `an interrupted deletion is completed at launch`() async throws {
        let directory = URL.temporaryDirectory.appending(path: "uitests", directoryHint: .isDirectory)
        let defaults = try #require(UserDefaults(suiteName: "pulse.uitests"))
        defaults.removePersistentDomain(forName: "pulse.uitests")
        try? FileManager.default.removeItem(at: directory)
        defer {
            defaults.removePersistentDomain(forName: "pulse.uitests")
            try? FileManager.default.removeItem(at: directory)
        }
        for isDemo in [false, true] {
            let database = try PulseDatabase(url: directory.appending(path: AppServices.fileName(isDemo: isDemo)))
            try await database.setSetting(.profile, UserProfile(name: "Before"))
        }
        let center = UNUserNotificationCenter.current()
        let alert = UNMutableNotificationContent()
        alert.body = "Next: Bench Press"
        // Refused without permission, which a test has not got. Then there is nothing to remove either.
        try? await center.add(UNNotificationRequest(identifier: "workout.rest", content: alert, trigger: UNTimeIntervalNotificationTrigger(timeInterval: 3600, repeats: false)))
        let before = Preferences(defaults: defaults)
        before.hasCompletedOnboarding = true
        before.isAppLockEnabled = true
        before.isErasing = true

        let model = AppModel(arguments: LaunchArguments(["-uiTesting"]))
        model.launch()
        for _ in 0..<250 where model.phase == .launching { try await Task.sleep(for: .milliseconds(20)) }
        #expect(model.phase == .onboarding)
        #expect(try await model.services?.database.setting(.profile).name != "Before")
        #expect(!FileManager.default.fileExists(atPath: directory.appending(path: AppServices.fileName(isDemo: true)).path))
        #expect(await center.pendingNotificationRequests().isEmpty)
        #expect(!model.preferences.isErasing && !model.preferences.isAppLockEnabled)
        await model.services?.stop()
    }
}
