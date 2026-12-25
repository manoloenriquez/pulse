import Foundation
import PulseCore
import Testing
@testable import Pulse

@Suite struct PreferencesTests {
    private let suite = "tests.\(UUID().uuidString)"
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }

    @Test func `private by default`() {
        let preferences = Preferences(defaults: defaults)
        #expect(!preferences.showsHealthOnLockScreen && !preferences.exportsWorkouts && !preferences.usesHealthKit)
        #expect(!preferences.notifications.showsHealthValues && !preferences.notifications.morningSummary)
        #expect(preferences.rawRetentionDays == nil && preferences.appearance == .dark)
    }

    @Test func `choices survive a relaunch`() {
        let first = Preferences(defaults: defaults)
        first.todaySections = [.journal, .recommendation]
        first.hiddenTodaySections = [.vitals]
        first.pinnedMetrics = [.steps]
        first.rawRetentionDays = 90
        first.notifications.bedtimeReminder = true
        let second = Preferences(defaults: defaults)
        #expect(second.todaySections.prefix(2) == [.journal, .recommendation])
        #expect(Set(second.todaySections) == Set(TodaySection.allCases), "sections unknown to an older version are appended")
        #expect(second.hiddenTodaySections == [.vitals] && second.pinnedMetrics == [.steps])
        #expect(second.rawRetentionDays == 90 && second.notifications.bedtimeReminder)
    }

    @Test func `reset restores every default`() {
        let preferences = Preferences(defaults: defaults)
        preferences.isAppLockEnabled = true
        preferences.showsHealthOnLockScreen = true
        preferences.hasCompletedOnboarding = true
        preferences.appearance = .light
        preferences.reset()
        for value in [preferences, Preferences(defaults: defaults)] {
            #expect(!value.isAppLockEnabled && !value.showsHealthOnLockScreen && !value.hasCompletedOnboarding && value.appearance == .dark)
        }
    }
}

@Suite struct FormattingTests {
    @Test func `units convert at the edge`() {
        let metric = MetricFormatter(units: .metric, weight: .kilograms), imperial = MetricFormatter(units: .imperial, weight: .pounds)
        #expect(metric.format(80, for: .bodyMass).unit == "kg")
        #expect(imperial.format(80, for: .bodyMass) == .init(value: imperial.number(176.4, 1), unit: "lb"))
        #expect(imperial.distance(1609.344).value == imperial.number(1, 2))
        #expect(metric.pace(secondsPerMeter: 0.3) == .init(value: "5:00", unit: "/km"))
        #expect(metric.format(0.97, for: .oxygenSaturation).joined == "97%")
    }

    @Test(arguments: [(0.0, "0m"), (45, "45m"), (60, "1h"), (432, "7h 12m"), (59.6, "1h")])
    func `durations`(minutes: Double, expected: String) { #expect(MetricFormatter.duration(minutes: minutes) == expected) }

    @Test func `intent answers never present old data as today`() {
        var snapshot = WidgetSnapshot.sample
        let end = snapshot.updatedAt.addingTimeInterval(20 * 3600), now = end.addingTimeInterval(-1)
        snapshot.expiresAt = nil
        #expect(TodayScoresIntent.sentence(for: snapshot, at: now).contains("no scores"), "a file from an older version does not say when its day ends")
        snapshot.expiresAt = end
        #expect(TodayScoresIntent.sentence(for: snapshot, at: end).contains("no scores"))
        #expect(TodayScoresIntent.sentence(for: nil, at: now).contains("no scores"))
        #expect(TodayScoresIntent.sentence(for: snapshot, at: now) == "Demo data. Recovery is 72, above your normal, you slept 7h 12m, strain is 31.")
        snapshot.recovery.value = nil
        snapshot.strain.value = nil
        snapshot.sleepDuration = nil
        #expect(TodayScoresIntent.sentence(for: snapshot, at: now) == "Pulse has no scores for today yet.")
    }
}
