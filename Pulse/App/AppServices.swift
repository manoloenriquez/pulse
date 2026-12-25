import Foundation
import PulseCore
import PulseDevices
import PulseServices
import PulseStore

/// One complete object graph. The user's own data and the demo each get their own, with separate files,
/// so nothing simulated can ever reach a real record.
final class AppServices {
    let isDemo: Bool
    let database: PulseDatabase
    let databaseURL: URL
    let coordinator: RollupCoordinator
    let refresher: SummaryRefresher
    let provider: any WearableProvider
    let recorder: RecordingService
    let history: HistoryStore
    let live: LiveMonitor
    let health: HealthController
    let workouts: WorkoutController
    let preferences: Preferences
    let now: () -> Date
    private var trimming: Task<Void, any Error>?
    private var isStopped = false

    init(isDemo: Bool, directory: URL, preferences: Preferences) throws {
        self.isDemo = isDemo
        self.preferences = preferences
        now = { Date() }
        databaseURL = directory.appending(path: Self.fileName(isDemo: isDemo))
        let database = try PulseDatabase(url: databaseURL)
        self.database = database
        coordinator = RollupCoordinator(database: database)
        refresher = SummaryRefresher(database: database, coordinator: coordinator)
        provider = isDemo ? SimulatedWearableProvider(scenario: preferences.demoScenario, seed: 11) : LinkedWearableProvider(base: BluetoothWearableProvider())
        let live = LiveMonitor(provider: provider)
        self.live = live
        recorder = RecordingService(database: database, provider: provider) { [weak live] isSaving in
            Task { @MainActor in live?.isSaving = isSaving }
        }
        history = HistoryStore(database: database, now: now)
        // The demo graph has no way to reach Apple Health at all.
        health = HealthController(database: database, preferences: preferences, isDemo: isDemo)
        workouts = WorkoutController(database: database, live: live, history: history, health: health, preferences: preferences, isDemo: isDemo)
    }

    /// Opens the store for reading first, then starts everything that writes.
    func start(progress: @escaping @Sendable (Double) -> Void) async throws {
        if isDemo {
            try await DemoSeeder(database: database).seedIfNeeded { progress($0 * 0.4) }
            try await coordinator.refresh { progress(0.4 + $0 * 0.6) }
        } else {
            try await database.noteTimeZone(.current, at: now())
        }
        // A backup or an older version may hold sources whose brand was not recognised yet.
        try await database.recogniseSources()
        await history.start()
        await refresher.start()
        live.start()
        await recorder.start()
        await workouts.restore()
        if !isDemo {
            Task { [coordinator] in try? await coordinator.refresh() }
            await health.start()
        }
    }

    /// Deletes detailed readings older than `days`. A new choice replaces one that is still being carried out.
    func trim(olderThan days: Int?) async throws {
        let previous = trimming
        previous?.cancel()
        guard let days, !isStopped else { return }
        let task = Task { [database, coordinator, now = now()] in
            _ = await previous?.result
            // Days that still wait for their calculation keep their readings.
            try await coordinator.finishRefresh()
            try Task.checkCancellation()
            try await database.trimRawData(olderThan: days, now: now)
        }
        trimming = task
        try await task.value
    }

    /// Returns once nothing in this graph reads or writes any more.
    func stop() async {
        isStopped = true
        trimming?.cancel()
        _ = await trimming?.result
        await workouts.suspend()
        await recorder.stop()
        await provider.disconnect()
        await refresher.stop()
        await health.stop()
        await coordinator.stop()
    }

    /// The simulated sensor connects by itself so that live screens have something to show.
    func connectDemoSensor() async {
        guard isDemo, let simulator = provider as? SimulatedWearableProvider else { return }
        await simulator.connect(to: simulator.deviceID)
    }

    /// Removes everything recorded or derived from the database.
    /// Everything that writes has to stop first; this graph cannot be used afterwards.
    func deleteEverything() async throws {
        await provider.disconnect()
        for device in history.devices { await provider.forget(device.id) }
        await stop()
        try await database.deleteEverything()
    }

    static func fileName(isDemo: Bool) -> String { isDemo ? "demo.sqlite" : "pulse.sqlite" }

    /// Removes the demo with the files SQLite keeps beside it.
    static func deleteDemo(in directory: URL) throws {
        for suffix in ["", "-wal", "-shm", "-journal"] {
            do {
                try FileManager.default.removeItem(at: directory.appending(path: fileName(isDemo: true) + suffix))
            } catch CocoaError.fileNoSuchFile {}
        }
    }
}
