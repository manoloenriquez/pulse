import Foundation
import Observation
import OSLog
import PulseCore
import PulseMetrics
import PulseStore
import UserNotifications

/// One local notification Pulse intends to have pending.
nonisolated struct PlannedNotification: Hashable, Sendable {
    enum Kind: String, CaseIterable, Sendable { case morning, bedtime, journal }
    let id: String
    let kind: Kind
    let fireDate: Date
    let title: String
    let body: String
    let link: String
}

/// The scheduling decision, separate from the system so that it can be tested.
///
/// Notifications are planned a week ahead as one-off requests, because a repeating trigger could
/// neither skip an evening that is already answered nor follow a bedtime that moves.
nonisolated enum NotificationPlanner {
    static let prefix = "pulse."
    static let horizon = 7

    struct Input: Sendable {
        var now: Date
        /// The user's current day and time zone.
        var today: LocalDay
        var timeZone: TimeZone
        var enabled: Set<PlannedNotification.Kind>
        var morningMinutes: Int
        var journalMinutes: Int
        var bedtimeLeadMinutes: Int
        var wakeMinutes: Int
        /// A reminder set for a time before this comes after midnight, at the end of the day it asks about.
        var dayStartMinutes = 0
        var sleepGoalMinutes: Double
        var history: [DailySummary]
        var eveningJournalDone: Bool
        var showsHealthValues: Bool
        var isDemo: Bool
    }

    static func plan(_ input: Input) -> [PlannedNotification] {
        var result: [PlannedNotification] = []
        // One extra day: tomorrow's lead time can fall on the previous evening.
        for offset in 0...horizon {
            let day = input.today + offset
            if input.enabled.contains(.morning), let notification = morning(day, input) { result.append(notification) }
            if input.enabled.contains(.bedtime), let notification = bedtime(wakingOn: day, input) { result.append(notification) }
            if input.enabled.contains(.journal), let notification = journal(day, input) { result.append(notification) }
        }
        return result.filter { $0.fireDate > input.now }.sorted { ($0.fireDate, $0.id) < ($1.fireDate, $1.id) }
    }

    /// The instant a wall-clock time happens on `day`. A time skipped by a clock change moves forward.
    static func date(on day: LocalDay, minutes: Int, in zone: TimeZone) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let wrapped = ((minutes % 1440) + 1440) % 1440
        return calendar.date(bySettingHour: wrapped / 60, minute: wrapped % 60, second: 0, of: day.start(in: zone))
    }

    private static func make(_ kind: PlannedNotification.Kind, _ day: LocalDay, at date: Date, title: String, body: String,
                             link: String, _ input: Input) -> PlannedNotification {
        PlannedNotification(id: "\(prefix)\(kind.rawValue).\(day)", kind: kind, fireDate: date,
                            title: title, body: input.isDemo ? "Demo data. \(body)" : body, link: link)
    }

    /// Delivered as scheduled earlier, so it can only invite a look unless the night is already known.
    private static func morning(_ day: LocalDay, _ input: Input) -> PlannedNotification? {
        guard let date = date(on: day, minutes: input.morningMinutes, in: input.timeZone) else { return nil }
        var body = "Open Pulse to see how your night went."
        if input.showsHealthValues, day == input.today, let row = input.history.first(where: { $0.day == day }) {
            var parts: [String] = []
            if let recovery = row.recovery.value { parts.append("Recovery \(Int(recovery.score.rounded()))") }
            if let sleep = row.sleep.value {
                let minutes = Int(sleep.asleepMinutes.rounded())
                parts.append("sleep \(minutes / 60)h \(minutes % 60)m")
            }
            if !parts.isEmpty { body = parts.joined(separator: ", ") + "." }
        }
        return make(.morning, day, at: date, title: "Good morning", body: body, link: "pulse://tab/today", input)
    }

    /// Fires `lead` before the suggested bedtime for the night that ends on `day`.
    private static func bedtime(wakingOn day: LocalDay, _ input: Input) -> PlannedNotification? {
        guard let wake = date(on: day, minutes: input.wakeMinutes, in: input.timeZone),
              let need = SleepPlanner.need(on: day, goalMinutes: input.sleepGoalMinutes, history: input.history),
              let bed = SleepPlanner.suggestedBedtime(wakeTime: wake, needMinutes: need, history: input.history) else { return nil }
        let fire = bed.addingTimeInterval(-Double(max(0, input.bedtimeLeadMinutes)) * 60)
        var body = "Your suggested bedtime is coming up."
        if input.showsHealthValues {
            var style = Date.FormatStyle.dateTime.hour().minute()
            style.timeZone = input.timeZone
            body = "Aim to be in bed around \(bed.formatted(style))."
        }
        // Named after the evening it belongs to, so that one night is never scheduled twice.
        return make(.bedtime, day - 1, at: fire, title: "Time to wind down", body: body, link: "pulse://metric/sleep", input)
    }

    private static func journal(_ day: LocalDay, _ input: Input) -> PlannedNotification? {
        if day == input.today, input.eveningJournalDone { return nil }
        let evening = input.journalMinutes < input.dayStartMinutes ? day + 1 : day
        guard let date = date(on: evening, minutes: input.journalMinutes, in: input.timeZone) else { return nil }
        return make(.journal, day, at: date, title: "Evening journal", body: "A minute to note how today went.",
                    link: "pulse://journal?day=\(day)", input)
    }

    /// Kinds that may fire in demo mode: only those switched on while already in it.
    static func demoKinds(enabled: Set<PlannedNotification.Kind>, inherited: Set<PlannedNotification.Kind>)
        -> (allowed: Set<PlannedNotification.Kind>, inherited: Set<PlannedNotification.Kind>) {
        // Switching an inherited one off and on again counts as turning it on here.
        let still = inherited.intersection(enabled)
        return (enabled.subtracting(still), still)
    }
}

nonisolated enum NotificationAuthorization: Sendable, Equatable { case notDetermined, denied, authorized }

/// Local notifications only. Nothing is ever sent from a server.
@Observable
final class NotificationScheduler: NSObject {
    private static let log = Logger(subsystem: "Pulse", category: "notifications")
    private static let scheduledKey = "notifications.scheduled"
    private static let inheritedKey = "notifications.demoInherited"

    @ObservationIgnored let preferences: Preferences
    @ObservationIgnored private weak var router: Router?
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private let defaults = UserDefaults.standard

    /// Settings shows "off in iOS Settings" when this is `denied`.
    private(set) var authorization = NotificationAuthorization.notDetermined

    init(preferences: Preferences) { self.preferences = preferences }

    func activate(router: Router) {
        self.router = router
        UNUserNotificationCenter.current().delegate = self
        Task { await refreshAuthorization() }
    }

    func refreshAuthorization() async {
        let status = await Self.systemStatus()
        authorization = status
    }

    /// Call when the user turns a reminder on. Never called on its own at launch.
    func requestPermission() async -> Bool {
        do {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        } catch {
            Self.log.error("Permission request failed: \(error.localizedDescription, privacy: .public)")
        }
        await refreshAuthorization()
        return authorization == .authorized
    }

    func reschedule(history: HistoryStore) async {
        generation += 1
        let current = generation
        await refreshAuthorization()
        let allowed = allowedKinds()
        var eveningDone = false
        if allowed.contains(.journal) {
            do {
                let questions = try await history.database.questions()
                let answers = try await history.database.answers(for: history.today)
                eveningDone = JournalLogic.isEveningDone(questions: questions, answered: Set(answers.map(\.questionID)))
            } catch {
                Self.log.error("Journal check failed: \(error.localizedDescription, privacy: .public)")
            }
        }
        guard current == generation else { return }
        removeScheduled()
        guard authorization == .authorized, !allowed.isEmpty, history.isLoaded else { return }

        let settings = preferences.notifications
        let plan = NotificationPlanner.plan(.init(
            now: history.currentDate, today: history.today, timeZone: history.timeline.timeZone(at: history.currentDate),
            enabled: allowed, morningMinutes: settings.morningMinutes, journalMinutes: settings.journalMinutes,
            bedtimeLeadMinutes: settings.bedtimeLeadMinutes, wakeMinutes: history.profile.typicalWakeMinutes,
            dayStartMinutes: history.timeline.dayStarts?.fallbackMinutes ?? 0,
            sleepGoalMinutes: history.profile.sleepGoalMinutes, history: history.recent,
            eveningJournalDone: eveningDone, showsHealthValues: settings.showsHealthValues, isDemo: preferences.isDemo))
        // Recorded before adding, so that `cancelAll` also removes a half-finished batch.
        defaults.set(plan.map(\.id), forKey: Self.scheduledKey)
        for item in plan {
            guard current == generation else { return }
            do {
                try await UNUserNotificationCenter.current().add(Self.request(item, timeZone: history.timeline.timeZone(at: item.fireDate)))
            } catch {
                Self.log.error("Scheduling failed: \(error.localizedDescription, privacy: .public)")
            }
        }
    }

    /// Removes only what this scheduler added. Workout timers keep theirs.
    func cancelAll() {
        generation += 1
        removeScheduled()
        Task { await Self.removeDelivered() }
        defaults.removeObject(forKey: Self.scheduledKey)
        defaults.removeObject(forKey: Self.inheritedKey)
    }

    /// For deleting all data. A rest alert can name an exercise, so it goes as well. Returns once iOS has removed them.
    func removeEverything() async {
        cancelAll()
        await Self.clearCenter()
    }

    @concurrent private nonisolated static func clearCenter() async {
        let center = UNUserNotificationCenter.current()
        center.removeAllPendingNotificationRequests()
        center.removeAllDeliveredNotifications()
        // Removing has no answer of its own. This question is answered after it.
        _ = await center.pendingNotificationRequests()
    }

    @concurrent private nonisolated static func removeDelivered() async {
        let center = UNUserNotificationCenter.current()
        let ids = await center.deliveredNotifications().map(\.request.identifier)
        center.removeDeliveredNotifications(withIdentifiers: ids.filter { $0.hasPrefix(NotificationPlanner.prefix) })
    }

    private func removeScheduled() {
        let ids = (defaults.stringArray(forKey: Self.scheduledKey) ?? []).filter { $0.hasPrefix(NotificationPlanner.prefix) }
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
    }

    private func allowedKinds() -> Set<PlannedNotification.Kind> {
        let settings = preferences.notifications
        var enabled: Set<PlannedNotification.Kind> = []
        if settings.morningSummary { enabled.insert(.morning) }
        if settings.bedtimeReminder { enabled.insert(.bedtime) }
        if settings.journalReminder { enabled.insert(.journal) }
        guard preferences.isDemo else {
            defaults.set(enabled.map(\.rawValue), forKey: Self.inheritedKey)
            return enabled
        }
        let inherited = Set((defaults.stringArray(forKey: Self.inheritedKey) ?? []).compactMap(PlannedNotification.Kind.init))
        let result = NotificationPlanner.demoKinds(enabled: enabled, inherited: inherited)
        defaults.set(result.inherited.map(\.rawValue), forKey: Self.inheritedKey)
        return result.allowed
    }

    @concurrent private nonisolated static func systemStatus() async -> NotificationAuthorization {
        switch await UNUserNotificationCenter.current().notificationSettings().authorizationStatus {
        case .notDetermined: .notDetermined
        case .denied: .denied
        default: .authorized
        }
    }

    private static func request(_ item: PlannedNotification, timeZone: TimeZone) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = item.title
        content.body = item.body
        content.sound = .default
        content.userInfo = ["link": item.link]
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: item.fireDate)
        components.calendar = calendar
        components.timeZone = timeZone
        return UNNotificationRequest(identifier: item.id, content: content,
                                     trigger: UNCalendarNotificationTrigger(dateMatching: components, repeats: false))
    }

    private func open(_ link: String) {
        guard let url = URL(string: link), let deepLink = DeepLink(url) else { return }
        router?.open(deepLink)
    }
}

extension NotificationScheduler: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            didReceive response: UNNotificationResponse) async {
        guard let link = response.notification.request.content.userInfo["link"] as? String else { return }
        await open(link)
    }
}
