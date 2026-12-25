import Foundation
import OSLog
import UserNotifications

/// One local notification at the end of a rest, for when the phone is locked or another app is open.
@Observable
final class RestNotifier {
    nonisolated private static let log = Logger(subsystem: "Pulse", category: "rest")
    nonisolated private static let identifier = "workout.rest"

    private let preferences: Preferences
    /// True when a rest alert would be useful but iOS was never asked.
    private(set) var canAsk = false
    @ObservationIgnored private var queue: Task<Void, Never>?

    init(preferences: Preferences) { self.preferences = preferences }

    func refresh() async {
        let status = await Self.authorization()
        canAsk = status == .notDetermined && preferences.notifications.restTimer
    }

    @concurrent private static func authorization() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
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
        let delay = end.timeIntervalSince(now)
        guard preferences.notifications.restTimer, delay > 1 else { return cancel() }
        let body = Self.body(nextUp: nextUp, showsValues: preferences.notifications.showsHealthValues)
        enqueue { await Self.replace(after: delay, body: body) }
    }

    /// The exercise and its load appear on the Lock Screen only if the user allows values there.
    nonisolated static func body(nextUp: String?, showsValues: Bool) -> String {
        guard showsValues, let nextUp else { return "Start your next set when you are ready." }
        return "Next: \(nextUp)"
    }

    func cancel() { enqueue { await Self.clear() } }

    /// Returns once the alert is really gone.
    func cancelAndWait() async {
        cancel()
        await queue?.value
    }

    /// One after the other, so that a cancellation can never be overtaken by the request before it.
    private func enqueue(_ work: @escaping @Sendable () async -> Void) {
        queue = Task { [queue] in
            await queue?.value
            await work()
        }
    }

    // These calls wait for a reply from another process, which must never hold up a tap on "done".

    @concurrent private static func clear() async {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    @concurrent private static func replace(after delay: TimeInterval, body: String) async {
        await clear()
        let center = UNUserNotificationCenter.current()
        guard await center.notificationSettings().authorizationStatus == .authorized else { return }
        let content = UNMutableNotificationContent()
        content.title = "Rest is over"
        content.body = body
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.userInfo = ["link": "pulse://workout/active"]
        do {
            try await center.add(UNNotificationRequest(identifier: identifier, content: content,
                                                       trigger: UNTimeIntervalNotificationTrigger(timeInterval: delay, repeats: false)))
        } catch { log.error("Rest alert not scheduled: \(error.localizedDescription, privacy: .public)") }
    }
}
