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
}
