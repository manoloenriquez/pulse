import Foundation
import HealthKit
import Observation
import OSLog
import PulseCore
import PulseServices
import PulseStore

/// Apple Health as the screens see it.
@MainActor @Observable
final class HealthController {
    enum Status: Equatable {
        case unavailable
        case off
        case syncing(progress: Double?)
        case idle
        case failed(String)
    }

    private(set) var status: Status
    private(set) var lastSync: Date?
    private(set) var lastReport: SyncReport?
    private(set) var exportError: String?
    /// This version reads more than the user was asked about when connecting.
    private(set) var canAskForMore = false
    var hasReceivedData: Bool { lastReport?.hasReceivedData == true }
    var emptyMessage: String? {
        guard status == .idle, let lastReport, !lastReport.locked, !hasReceivedData else { return nil }
        return "No readable data was found. In the Health app, tap your profile picture, then Apps and Services, then Pulse to check access."
    }

    private static let log = Logger(subsystem: "Pulse", category: "health.sync")
    private let preferences: Preferences
    private let source: HealthKitSource?
    private let engine: HealthSyncEngine?
    private let observers = HealthObservers()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var active = false
    private let database: PulseDatabase

    init(database: PulseDatabase, preferences: Preferences, isDemo: Bool) {
        self.preferences = preferences
        self.database = database
        guard !isDemo, HKHealthStore.isHealthDataAvailable() else {
            status = .unavailable
            source = nil
            engine = nil
            return
        }
        let source = HealthKitSource()
        self.source = source
        engine = HealthSyncEngine(database: database, source: source)
        status = .off
    }

    /// Authorization completion only means the system finished presenting the request.
    func connect() async {
        guard let source else { return }
        let token = generation
        do {
            try await source.requestAuthorization()
            guard token == generation else { return }
            preferences.usesHealthKit = true
            await start()
            await sync()
        } catch {
            guard token == generation else { return }
            status = .failed("Pulse couldn’t connect to Apple Health. Try again.")
        }
    }

    /// Asks about what this version can read in addition, then looks at the workouts already imported once more.
    func askForMore() async {
        guard let source, let engine, active else { return }
        let token = generation
        do {
            try await source.requestAuthorization()
            if preferences.exportsWorkouts { try await source.requestSharing() }
            guard token == generation else { return }
            try await engine.requestSecondReading()
            await checkForMore()
            await sync()
        } catch {
            guard token == generation else { return }
            status = .failed("Pulse couldn’t ask Apple Health. Try again.")
        }
    }

    private func checkForMore() async {
        guard let source else { return }
        canAskForMore = await source.hasMoreToAsk(sharing: preferences.exportsWorkouts)
    }

    /// Turns on saving workouts to Apple Health. Returns whether the user allowed it.
    func enableExport() async -> Bool {
        guard let source else { return false }
        let token = generation
        try? await source.requestSharing()
        let isAllowed = await source.canShareWorkouts()
        // The user may have disconnected while the question was open. That decision is the newer one.
        guard token == generation, preferences.usesHealthKit else { return false }
        preferences.exportsWorkouts = isAllowed
        preferences.exportsSince = isAllowed ? .now : nil
        return isAllowed
    }

    func disableExport() {
        preferences.exportsWorkouts = false
        preferences.exportsSince = nil
        exportError = nil
    }

    func disconnect() async {
        guard let source else { return }
        preferences.usesHealthKit = false
        // Connecting again later must not send workouts without a new decision.
        disableExport()
        await stop()
        do {
            try await source.store.disableAllBackgroundDelivery()
        } catch {
            status = .failed("Pulse couldn’t turn off background updates. Try disconnecting again.")
        }
    }

    func start() async {
        guard let source, preferences.usesHealthKit, !active else { return }
        active = true
        status = .idle
        await checkForMore()
        observers.start(source) { [weak self] in await self?.sync(budget: .seconds(18)) }
    }

    func stop() async {
        guard let source else { return }
        generation += 1
        active = false
        canAskForMore = false
        status = .off
        await engine?.stop()
        await observers.stop(source)
    }

    func sync() async {
        guard active, preferences.usesHealthKit else { return }
        await exportMissed()
        await sync(budget: nil)
    }

    /// Workouts that could not be written when they ended, for example because the iPhone was locked.
    private func exportMissed() async {
        guard preferences.exportsWorkouts, let since = preferences.exportsSince, since < .now,
              let workouts = try? await database.workouts(in: DateInterval(start: since, end: .now)) else { return }
        for workout in workouts where workout.origin != .imported && workout.exportedHealthKitID == nil { await export(workout) }
    }

    private func sync(budget: Duration?) async {
        guard active, preferences.usesHealthKit, let engine else { return }
        let token = generation
        status = .syncing(progress: nil)
        let report = await engine.sync(budget: budget) { [weak self] progress in
            await self?.update(progress, token: token)
        }
        guard token == generation else { return }
        status = .idle
        // AppModel calls sync again on activation once protected data is accessible.
        guard !report.locked, !report.interrupted else { return }
        lastReport = report
        if report.failed.isEmpty {
            lastSync = report.finished
        } else {
            status = .failed("Some Apple Health data couldn’t sync. Try again.")
        }
        Self.log.info("Received \(report.total) records, \(report.failed.count) types failed, \(report.routeFailures) routes skipped")
    }

    private func update(_ progress: Double, token: Int) {
        if token == generation { status = .syncing(progress: progress) }
    }

    func export(_ workout: Workout) async {
        guard let engine, active, preferences.usesHealthKit, preferences.exportsWorkouts else { return }
        exportError = nil
        do {
            try await engine.export(workout, enabled: preferences.exportsWorkouts, isDemo: preferences.isDemo)
        } catch HKError.errorDatabaseInaccessible {
            // The next sync tries again.
        } catch {
            exportError = "A workout could not be saved to Apple Health. It is safe in Pulse, which tries again the next time you open it."
        }
    }
}
