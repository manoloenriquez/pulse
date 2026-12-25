import ActivityKit
import Foundation
import OSLog

/// Mirrors the running workout to the Lock Screen and the Dynamic Island.
///
/// The clock and the rest countdown run by themselves there. Updates are only sent when something else changes:
/// at once for a pause, a resume or a rest, otherwise at most every few seconds.
final class WorkoutLiveActivityController {
    typealias State = WorkoutActivityAttributes.ContentState
    private static let log = Logger(subsystem: "Pulse", category: "live-activity")
    static let minimumInterval: TimeInterval = 8
    /// After this long without an update the heart rate is no longer shown as current.
    static let freshness: TimeInterval = 25

    private var activityID: String?
    private var shown: State?
    private var lastUpdate = Date.distantPast
    /// Updates are sent one after the other, so a late one can never overwrite a newer one.
    private var queue: Task<Void, Never>?

    func start(title: String, symbolName: String, state: State, at date: Date) {
        activityID = nil
        // Ending runs later than the request below, so it has to know which activity is the new one.
        defer { endAll(except: activityID) }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        do {
            let activity = try Activity.request(attributes: WorkoutActivityAttributes(title: title, symbolName: symbolName),
                                                content: content(state, at: date))
            activityID = activity.id
            shown = state
            lastUpdate = date
        } catch {
            Self.log.notice("Live Activity not started: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Takes over an activity that outlived the app, or starts a new one.
    func resume(title: String, symbolName: String, state: State, at date: Date) {
        guard let existing = Activity<WorkoutActivityAttributes>.activities.first(where: {
            $0.activityState == .active && $0.attributes.title == title && $0.attributes.symbolName == symbolName
        }) else { return start(title: title, symbolName: symbolName, state: state, at: date) }
        activityID = existing.id
        endAll(except: existing.id)
        update(state, at: date, isUrgent: true)
    }

    func update(_ state: State, at date: Date, isUrgent: Bool = false) {
        guard let activityID, state != shown || state.heartRate != nil else { return }
        guard isUrgent || date.timeIntervalSince(lastUpdate) >= Self.minimumInterval else { return }
        shown = state
        lastUpdate = date
        let content = content(state, at: date)
        enqueue { await Self.update(activityID, content) }
    }

    func end() {
        activityID = nil
        shown = nil
        endAll(except: nil)
    }

    private func endAll(except kept: String?) { enqueue { await Self.endActivities(except: kept) } }

    private func content(_ state: State, at date: Date) -> ActivityContent<State> {
        ActivityContent(state: state, staleDate: state.heartRate == nil ? nil : date.addingTimeInterval(Self.freshness))
    }

    private func enqueue(_ work: @escaping @Sendable () async -> Void) {
        queue = Task { [queue] in
            await queue?.value
            await work()
        }
    }

    // `Activity` is not Sendable, so it is looked up where it is used.
    @concurrent private static func update(_ id: String, _ content: ActivityContent<State>) async {
        for activity in Activity<WorkoutActivityAttributes>.activities where activity.id == id { await activity.update(content) }
    }

    @concurrent private static func endActivities(except kept: String?) async {
        for activity in Activity<WorkoutActivityAttributes>.activities where activity.id != kept {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }
}
