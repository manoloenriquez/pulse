import Foundation
import OSLog
import PulseCore
import PulseDevices
import PulseServices
import PulseStore
import UIKit
import WidgetKit

/// Owns the current object graph and decides between onboarding, loading and the app itself.
@Observable
final class AppModel {
    enum Phase: Equatable {
        case launching
        case preparingDemo(Double)
        case onboarding
        case ready
        case failed(String)
    }

    private static let log = Logger(subsystem: "Pulse", category: "app")

    let preferences: Preferences
    let router = Router()
    let watch: WatchLink
    let notifications: NotificationScheduler
    private(set) var phase: Phase = .launching
    private(set) var services: AppServices?
    /// Told once, on whatever screen is open. Used when an action replaced the screens that started it.
    var notice: Notice?

    struct Notice: Equatable { let title: String, text: String }

    @ObservationIgnored private let directory: URL
    /// Counts how often the app looked at the clock again, because a wait for a time does not notice that the clock was set.
    private(set) var clockChecks = 0
    @ObservationIgnored private var launchTask: Task<Void, Never>?
    @ObservationIgnored private var publisher: Task<Void, Never>?

    init(arguments: LaunchArguments = .current) {
        if arguments.isUITesting {
            // Tests get their own preferences and files and always start clean.
            let suite = "pulse.uitests"
            let defaults = UserDefaults(suiteName: suite) ?? .standard
            directory = URL.temporaryDirectory.appending(path: "uitests", directoryHint: .isDirectory)
            if arguments.resetsState {
                defaults.removePersistentDomain(forName: suite)
                try? FileManager.default.removeItem(at: directory)
            }
            preferences = Preferences(defaults: defaults)
        } else {
            directory = URL.applicationSupportDirectory.appending(path: "Pulse", directoryHint: .isDirectory)
            preferences = Preferences()
        }
        if arguments.isDemo {
            preferences.isDemo = true
            preferences.hasCompletedOnboarding = true
        }
        if arguments.isUITesting { preferences.demoScenario = arguments.scenario ?? .steady }
        if let appearance = arguments.appearance { preferences.appearance = appearance }
        watch = WatchLink(preferences: preferences)
        notifications = NotificationScheduler(preferences: preferences)
        if let link = arguments.link { router.open(link) }
        // An export that was being shared when the app was closed.
        DataSettingsView.clearTemporaryFiles()
    }

    /// Safe to call from both the app delegate (background launches) and the first scene.
    func launch() {
        guard launchTask == nil else { return }
        watch.activate()
        launchTask = Task { await open(isDemo: preferences.isDemo) }
    }

    func setDemo(_ isDemo: Bool) async {
        preferences.isDemo = isDemo
        if isDemo { preferences.hasCompletedOnboarding = true }
        router.reset()
        await open(isDemo: isDemo)
    }

    /// Starts the demo again with a sensor that behaves differently. History stays as it is.
    func setDemoScenario(_ scenario: SimulationScenario) async {
        guard preferences.isDemo, scenario != preferences.demoScenario else { return }
        preferences.demoScenario = scenario
        await open(isDemo: true)
    }

    func finishOnboarding() {
        preferences.hasCompletedOnboarding = true
        phase = .ready
        Task { await services?.health.sync() }
    }

    func retry() { launchTask = Task { await open(isDemo: preferences.isDemo) } }

    func deleteEverything() async throws {
        publisher?.cancel()
        preferences.isErasing = true
        do {
            try await services?.deleteEverything()
        } catch {
            // Nothing is running any more, so start again with whatever is still there. The user is told and decides.
            preferences.isErasing = false
            services = nil
            await open(isDemo: preferences.isDemo)
            throw error
        }
        services = nil
        // Still marked as erasing, so this completes the rest, now or at the next launch.
        await open(isDemo: false)
    }

    /// Everything outside the database. Clears the mark that a deletion is under way, but only once all of it is gone.
    private func finishErasing() async throws {
        try AppServices.deleteDemo(in: directory)
        await notifications.removeEverything()
        DataSettingsView.clearTemporaryFiles()
        WidgetSnapshotStore.delete()
        router.reset()
        preferences.reset()
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Throws while nothing has changed yet if the file is no usable backup. After that the result arrives as a notice,
    /// because every screen is rebuilt.
    func restore(from file: URL) async throws {
        guard let services, !services.isDemo else { return }
        try await services.database.checkBackup(file)
        publisher?.cancel()
        phase = .launching
        watch.attach(nil)
        await services.stop()
        self.services = nil
        var result = Notice(title: "Backup restored", text: "Your data is back.")
        do { try await services.database.restore(from: file) } catch {
            Self.log.error("Restore failed: \(error.localizedDescription, privacy: .public)")
            result = Notice(title: "The backup was not restored", text: "Your data is unchanged. Check that there is enough free storage and try again.")
        }
        router.reset()
        await open(isDemo: false)
        notice = result
    }

    func becameActive() async {
        guard let services, phase == .ready else { return }
        // Also called when the day ends while the iPhone is locked, which says nothing about being awake. Noted before anything
        // that takes time, because a glance at the app is enough.
        let seenAwake = UIApplication.shared.applicationState == .active ? services.now() : nil
        if !services.isDemo { try? await services.database.noteTimeZone(.current, at: services.now()) }
        await services.history.refreshClock()
        clockChecks += 1
        await services.health.sync()
        try? await services.coordinator.refresh(seenAwake: seenAwake)
        await notifications.reschedule(history: services.history)
    }

    /// Moves an open app on to the next day. iOS only reports midnight, which is not when a day ends here.
    /// Runs as long as the screens are open, and starts again whenever the end of the day or the clock may have moved.
    func followDay(_ history: HistoryStore) async {
        repeat {
            let left = history.todayEnds.timeIntervalSince(history.currentDate)
            // Already over only if the store could not be read just now. Try again, but not at once.
            do { try await Task.sleep(for: .seconds(left > 0 ? left + 1 : 60)) } catch { return }
        } while history.currentDate < history.todayEnds
        // On its own, because the new day replaces the task this runs in.
        Task { await becameActive() }
    }

    /// Runs inside a short background assertion, so the last readings are on disk before iOS suspends the app.
    func enteredBackground() {
        guard let services else { return }
        var assertion = UIBackgroundTaskIdentifier.invalid
        let end: @MainActor @Sendable () -> Void = {
            if assertion != .invalid { UIApplication.shared.endBackgroundTask(assertion) }
            assertion = .invalid
        }
        assertion = UIApplication.shared.beginBackgroundTask(expirationHandler: end)
        Task {
            await services.recorder.flush()
            await services.workouts.persist()
            publishWidgets()
            await notifications.reschedule(history: services.history)
            end()
        }
    }

    private func open(isDemo wantsDemo: Bool) async {
        // Set when the app was closed while everything was being deleted. That is completed first.
        let isErasing = preferences.isErasing
        let isDemo = wantsDemo && !isErasing
        phase = isDemo ? .preparingDemo(0) : .launching
        publisher?.cancel()
        watch.attach(nil)
        if let services { await services.stop() }
        services = nil
        do {
            if isErasing {
                try await PulseDatabase(url: directory.appending(path: AppServices.fileName(isDemo: false))).deleteEverything()
                try await finishErasing()
            }
            let services = try AppServices(isDemo: isDemo, directory: directory, preferences: preferences)
            try await services.start { [weak self] fraction in
                Task { @MainActor in
                    guard let self, case .preparingDemo(let shown) = self.phase, fraction > shown else { return }
                    self.phase = .preparingDemo(fraction)
                }
            }
            self.services = services
            watch.attach(services)
            await services.connectDemoSensor()
            phase = preferences.hasCompletedOnboarding ? .ready : .onboarding
            watchForWidgets(services.database)
            if let days = preferences.rawRetentionDays, !isDemo {
                // Tidying up must never keep anyone from opening the app. The next launch tries again.
                Task {
                    do { try await services.trim(olderThan: days) } catch is CancellationError {} catch {
                        Self.log.error("Old readings not removed: \(error.localizedDescription, privacy: .public)")
                    }
                }
            }
        } catch {
            Self.log.error("Could not open: \(error.localizedDescription, privacy: .public)")
            phase = .failed(preferences.isErasing
                ? "Pulse could not finish deleting your data. Try again, or restart your iPhone if this keeps happening."
                : "Your data could not be opened. Nothing has been deleted. Try again, or restart your iPhone if this keeps happening.")
        }
    }

    // MARK: - Widgets

    private func watchForWidgets(_ database: PulseDatabase) {
        publisher = Task { [weak self] in
            self?.publishWidgets()
            for await domains in database.changes() where !domains.isDisjoint(with: [.summaries, .journal, .workouts]) {
                // The history store reads the same change first.
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled else { return }
                self?.publishWidgets()
            }
        }
    }

    func publishWidgets() {
        guard let services, preferences.hasCompletedOnboarding else { return }
        let snapshot = WidgetSnapshot(history: services.history, isDemo: services.isDemo,
                                      showsOnLockScreen: preferences.showsHealthOnLockScreen)
        guard var previous = WidgetSnapshotStore.read() else { return save(snapshot) }
        previous.updatedAt = snapshot.updatedAt
        if previous != snapshot { save(snapshot) }
    }

    private func save(_ snapshot: WidgetSnapshot) {
        do {
            try WidgetSnapshotStore.write(snapshot)
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            Self.log.error("Widget snapshot failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}

/// Command-line switches for the Demo scheme and for UI tests.
struct LaunchArguments {
    var isDemo = false
    var isUITesting = false
    var resetsState = false
    var appearance: Appearance?
    var link: DeepLink?
    var scenario: SimulationScenario?

    static var current: LaunchArguments { LaunchArguments(ProcessInfo.processInfo.arguments) }

    init(_ arguments: [String]) {
        isDemo = arguments.contains("-demo")
        #if DEBUG
        isUITesting = arguments.contains("-uiTesting")
        resetsState = arguments.contains("-resetState")
        func value(_ name: String) -> String? {
            arguments.firstIndex(of: name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        }
        appearance = value("-appearance").flatMap(Appearance.init)
        scenario = value("-sensor").flatMap(SimulationScenario.init)
        link = value("-open").flatMap(URL.init(string:)).flatMap(DeepLink.init)
        #endif
    }
}
