import Foundation
import PulseCore
import PulseStore

/// Apple Health as the screens see it.
@Observable
final class HealthController {
    enum Status: Equatable {
        /// Not offered on this device, or the demo is running.
        case unavailable
        case off
        case syncing(progress: Double?)
        case idle
        case failed(String)
    }

    private(set) var status: Status
    private(set) var lastSync: Date?

    init(database: PulseDatabase, preferences: Preferences, isDemo: Bool) { status = isDemo ? .unavailable : .off }

    /// Asks for access, then imports. HealthKit never reveals whether reading was allowed.
    func connect() async {}
    func disconnect() async {}
    func start() async {}
    func stop() async {}
    func sync() async {}
    /// Saves a finished workout to Apple Health when the user turned that on.
    func export(_ workout: Workout) async {}
}
