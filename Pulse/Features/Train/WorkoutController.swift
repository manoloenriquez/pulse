import Foundation
import PulseCore
import PulseStore

/// The workout in progress, if any.
@Observable
final class WorkoutController {
    var isActive: Bool { false }

    init(database: PulseDatabase, live: LiveMonitor, history: HistoryStore, health: HealthController,
         preferences: Preferences, isDemo: Bool) {}

    /// Picks up a session that was running when the app was closed.
    func restore() async {}
    func persist() async {}
}
