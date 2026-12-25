import Foundation
import PulseCore
import PulseDevices
import PulseServices
import PulseStore
import Testing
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
            provider = services.provider as? BluetoothWearableProvider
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
        try await services.trim(olderThan: 90)
        try await services.trim(olderThan: nil)
        await services.stop()
        // Ignored, like everything that arrives after the graph was replaced.
        try await services.trim(olderThan: 90)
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
        #expect(!model.preferences.isErasing && !model.preferences.isAppLockEnabled)
        await model.services?.stop()
    }
}
