import Foundation
import Observation
import PulseCore
import PulseDevices
import SwiftUI

enum Appearance: String, CaseIterable, Codable {
    case dark, light, system
    var colorScheme: ColorScheme? {
        switch self {
        case .dark: .dark
        case .light: .light
        case .system: nil
        }
    }
}

/// Sections of the Today screen that can be reordered and hidden. The scores themselves always stay.
enum TodaySection: String, CaseIterable, Codable, Identifiable {
    case recommendation, tonight, contributors, vitals, timeline, training, journal
    var id: String { rawValue }
    var title: String {
        switch self {
        case .recommendation: "Suggestion for today"
        case .contributors: "What shaped your recovery"
        case .vitals: "Pinned metrics"
        case .timeline: "Day timeline"
        case .training: "Training"
        case .journal: "Journal"
        case .tonight: "Tonight"
        }
    }
}

struct NotificationPreferences: Codable, Hashable {
    var morningSummary = false
    var morningMinutes = 7 * 60 + 30
    var bedtimeReminder = false
    var bedtimeLeadMinutes = 45
    var journalReminder = false
    var journalMinutes = 21 * 60
    var restTimer = true
    /// When off, notifications carry no numbers.
    var showsHealthValues = false
}

/// Lightweight per-device preferences in `UserDefaults`. Health data and the profile live in the database.
@Observable
final class Preferences {
    @ObservationIgnored private let defaults: UserDefaults

    var hasCompletedOnboarding: Bool { didSet { defaults.set(hasCompletedOnboarding, forKey: "onboarding.completed") } }
    var isDemo: Bool { didSet { defaults.set(isDemo, forKey: "mode.demo") } }
    /// How the simulated sensor behaves in the demo.
    var demoScenario: SimulationScenario { didSet { defaults.set(demoScenario.rawValue, forKey: "demo.scenario") } }
    var appearance: Appearance { didSet { defaults.set(appearance.rawValue, forKey: "appearance") } }
    var isAppLockEnabled: Bool { didSet { defaults.set(isAppLockEnabled, forKey: "lock.enabled") } }
    var showsHealthOnLockScreen: Bool { didSet { defaults.set(showsHealthOnLockScreen, forKey: "lockscreen.values") } }
    var usesHealthKit: Bool { didSet { defaults.set(usesHealthKit, forKey: "healthkit.enabled") } }
    var exportsWorkouts: Bool { didSet { defaults.set(exportsWorkouts, forKey: "healthkit.export") } }
    /// Workouts that ended after this moment belong in Apple Health. Older ones stay where they are.
    var exportsSince: Date? { didSet { defaults.set(exportsSince, forKey: "healthkit.export.since") } }
    /// Workouts started on the iPhone also start on a paired Apple Watch, for its heart rate.
    var usesAppleWatch: Bool { didSet { defaults.set(usesAppleWatch, forKey: "watch.enabled") } }
    /// Workouts whose end or saved copy an Apple Watch has not confirmed yet.
    private(set) var sharedWorkouts: [SharedWorkout] { didSet { store(sharedWorkouts, "watch.shared") } }
    var isTodayCompact: Bool { didSet { defaults.set(isTodayCompact, forKey: "today.compact") } }
    var todaySections: [TodaySection] { didSet { store(todaySections, "today.sections") } }
    var hiddenTodaySections: Set<TodaySection> { didSet { store(hiddenTodaySections, "today.hidden") } }
    var pinnedMetrics: [MetricID] { didSet { store(pinnedMetrics, "today.pinned") } }
    var notifications: NotificationPreferences { didSet { store(notifications, "notifications") } }
    /// `nil` keeps raw samples forever.
    var rawRetentionDays: Int? { didSet { defaults.set(rawRetentionDays ?? 0, forKey: "retention.days") } }

    /// Set while everything is being deleted. Still set at launch means that the app was closed halfway.
    var isErasing: Bool { didSet { defaults.set(isErasing, forKey: "erasing") } }

    static let defaultPinned: [MetricID] = [.hrvRMSSD, .restingHeartRate, .steps, .energy]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        hasCompletedOnboarding = defaults.bool(forKey: "onboarding.completed")
        isDemo = defaults.bool(forKey: "mode.demo")
        demoScenario = defaults.string(forKey: "demo.scenario").flatMap(SimulationScenario.init) ?? .steady
        appearance = defaults.string(forKey: "appearance").flatMap(Appearance.init) ?? .dark
        isAppLockEnabled = defaults.bool(forKey: "lock.enabled")
        showsHealthOnLockScreen = defaults.bool(forKey: "lockscreen.values")
        usesHealthKit = defaults.bool(forKey: "healthkit.enabled")
        exportsWorkouts = defaults.bool(forKey: "healthkit.export")
        exportsSince = defaults.object(forKey: "healthkit.export.since") as? Date
        usesAppleWatch = defaults.object(forKey: "watch.enabled") as? Bool ?? true
        sharedWorkouts = Self.load("watch.shared", defaults) ?? []
        isTodayCompact = defaults.bool(forKey: "today.compact")
        let saved: [TodaySection] = Self.load("today.sections", defaults) ?? []
        // Sections added in a later version appear at the end instead of disappearing.
        todaySections = saved + TodaySection.allCases.filter { !saved.contains($0) }
        hiddenTodaySections = Self.load("today.hidden", defaults) ?? []
        pinnedMetrics = Self.load("today.pinned", defaults) ?? Self.defaultPinned
        notifications = Self.load("notifications", defaults) ?? NotificationPreferences()
        let days = defaults.integer(forKey: "retention.days")
        rawRetentionDays = days > 0 ? days : nil
        isErasing = defaults.bool(forKey: "erasing")
    }

    func reset() {
        for key in ["onboarding.completed", "mode.demo", "demo.scenario", "appearance", "lock.enabled", "lockscreen.values", "healthkit.enabled",
                    "healthkit.export", "healthkit.export.since", "watch.enabled", "watch.shared", "today.compact", "today.sections", "today.hidden", "today.pinned", "notifications", "retention.days"] {
            defaults.removeObject(forKey: key)
        }
        let fresh = Preferences(defaults: defaults)
        hasCompletedOnboarding = false
        isDemo = false
        demoScenario = .steady
        appearance = fresh.appearance
        isAppLockEnabled = false
        showsHealthOnLockScreen = false
        usesHealthKit = false
        exportsWorkouts = false
        exportsSince = nil
        usesAppleWatch = true
        sharedWorkouts = []
        isTodayCompact = false
        todaySections = fresh.todaySections
        hiddenTodaySections = []
        pinnedMetrics = fresh.pinnedMetrics
        notifications = fresh.notifications
        rawRetentionDays = nil
        // Last, so that an interrupted reset is repeated.
        isErasing = false
    }

    func shared(_ id: UUID) -> SharedWorkout? { sharedWorkouts.first { $0.id == id } }

    /// Replaces the note about this workout. Notes that no watch will answer any more go.
    func keep(_ workout: SharedWorkout) {
        let recent = sharedWorkouts.filter { $0.id != workout.id && $0.start.timeIntervalSinceNow > -3 * 86_400 }
        sharedWorkouts = recent + [workout]
    }

    func forgetShared(_ id: UUID) { sharedWorkouts.removeAll { $0.id == id } }

    private func store(_ value: some Encodable, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ key: String, _ defaults: UserDefaults) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(T.self, from: $0) }
    }
}
