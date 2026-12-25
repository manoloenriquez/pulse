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
    @ObservationIgnored private var deferredExports: Set<UUID> = []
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

    /// Turns on saving workouts to Apple Health. Returns whether the user allowed it.
    func enableExport() async -> Bool {
        guard let source else { return false }
        try? await source.requestSharing()
        let isAllowed = await source.canShareWorkouts()
        preferences.exportsWorkouts = isAllowed
        return isAllowed
    }

    func disconnect() async {
        guard let source else { return }
        preferences.usesHealthKit = false
        deferredExports.removeAll()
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
        observers.start(source) { [weak self] in await self?.sync(budget: .seconds(18)) }
    }

    func stop() async {
        guard let source else { return }
        generation += 1
        active = false
        status = .off
        await engine?.stop()
        await observers.stop(source)
    }

    func sync() async {
        guard active, preferences.usesHealthKit else { return }
        if !preferences.exportsWorkouts { deferredExports.removeAll() }
        for id in deferredExports {
            do {
                if let workout = try await database.workout(id: id) { await export(workout) }
                else { deferredExports.remove(id) }
            } catch {
                exportError = "Pulse couldn’t open your workout. Try again."
            }
        }
        await sync(budget: nil)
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
        deferredExports.remove(workout.id)
        do {
            try await engine.export(workout, enabled: preferences.exportsWorkouts, isDemo: preferences.isDemo)
        } catch HKError.errorDatabaseInaccessible {
            deferredExports.insert(workout.id)
        } catch {
            exportError = "Your workout is saved in Pulse. Try saving it to Apple Health again."
        }
    }
}
