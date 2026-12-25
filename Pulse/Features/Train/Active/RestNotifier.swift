import Foundation
import OSLog
import UserNotifications

/// One local notification at the end of a rest, for when the phone is locked or another app is open.
@Observable
final class RestNotifier {
    private static let log = Logger(subsystem: "Pulse", category: "rest")
    private static let identifier = "workout.rest"

    private let preferences: Preferences
    /// True when a rest alert would be useful but iOS was never asked.
    private(set) var canAsk = false

    init(preferences: Preferences) { self.preferences = preferences }

    func refresh() async {
        let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        canAsk = status == .notDetermined && preferences.notifications.restTimer
    }

    /// Called from a button next to a running rest timer, so the reason for the request is on screen.
    func ask() async {
        do {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        } catch {
            Self.log.error("Permission request failed: \(error.localizedDescription, privacy: .public)")
        }
        await refresh()
    }

    func decline() {
        preferences.notifications.restTimer = false
        canAsk = false
    }

    func schedule(end: Date, nextUp: String?, now: Date) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
        let delay = end.timeIntervalSince(now)
        guard preferences.notifications.restTimer, delay > 1 else { return }
        Task {
            guard await center.notificationSettings().authorizationStatus == .authorized else { return }
            let content = UNMutableNotificationContent()
            content.title = "Rest is over"
            content.body = nextUp.map { "Next: \($0)" } ?? "Start your next set when you are ready."
            content.sound = .default
            content.interruptionLevel = .timeSensitive
            content.userInfo = ["link": "pulse://workout/active"]
            do {
                try await center.add(UNNotificationRequest(identifier: Self.identifier, content: content,
                                                           trigger: UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)))
            } catch { Self.log.error("Rest alert not scheduled: \(error.localizedDescription, privacy: .public)") }
        }
    }

    func cancel() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [Self.identifier])
        center.removeDeliveredNotifications(withIdentifiers: [Self.identifier])
    }
}
