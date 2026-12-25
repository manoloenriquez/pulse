import Foundation
import PulseCore
import UserNotifications

/// Local notifications only. Nothing is ever sent from a server.
@Observable
final class NotificationScheduler: NSObject {
    @ObservationIgnored let preferences: Preferences
    init(preferences: Preferences) { self.preferences = preferences }
    func activate(router: Router) {}
    func reschedule(history: HistoryStore) async {}
    func cancelAll() {}
}
