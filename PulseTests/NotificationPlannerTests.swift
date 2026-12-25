import Foundation
import PulseCore
import Testing
@testable import Pulse

@Suite("Notification planning")
struct NotificationPlannerTests {
    private let zone = TimeZone(identifier: "Europe/Berlin")!
    /// Friday before the clocks go forward in Berlin.
    private let friday = LocalDay(year: 2026, month: 3, day: 27)!

    private func input(_ enabled: Set<PlannedNotification.Kind>, hour: Int = 12) -> NotificationPlanner.Input {
        NotificationPlanner.Input(
            now: NotificationPlanner.date(on: friday, minutes: hour * 60, in: zone)!, today: friday, timeZone: zone,
            enabled: enabled, morningMinutes: 7 * 60 + 30, journalMinutes: 21 * 60, bedtimeLeadMinutes: 45,
            wakeMinutes: 7 * 60, sleepGoalMinutes: 480, history: [], eveningJournalDone: false,
            showsHealthValues: false, isDemo: false)
    }

    private func clock(_ date: Date) -> Int {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return parts.hour! * 60 + parts.minute!
    }

    @Test func nothingEnabledPlansNothing() {
        #expect(NotificationPlanner.plan(input([])).isEmpty)
    }

    @Test func pastTimesAreDroppedAndTheRestKeepsItsWallClockAcrossDST() {
        let plan = NotificationPlanner.plan(input([.morning]))
        #expect(!plan.contains { $0.id == "pulse.morning.\(friday)" })
        #expect(plan.count == NotificationPlanner.horizon)
        #expect(plan.allSatisfy { clock($0.fireDate) == 7 * 60 + 30 })
        // The night the clocks change is an hour shorter.
        let saturday = plan[0].fireDate, sunday = plan[1].fireDate
        #expect(sunday.timeIntervalSince(saturday) == 23 * 3600)
    }

    @Test func anAnsweredEveningSkipsOnlyTodaysReminder() {
        var answered = input([.journal])
        answered.eveningJournalDone = true
        let plan = NotificationPlanner.plan(answered)
        #expect(!plan.contains { $0.id == "pulse.journal.\(friday)" })
        #expect(plan.first?.id == "pulse.journal.\(friday + 1)")
        #expect(plan.first?.link == "pulse://journal?day=\(friday + 1)")
        #expect(NotificationPlanner.plan(input([.journal])).first?.id == "pulse.journal.\(friday)")
    }

    @Test func aReminderAfterMidnightAsksAboutTheDayThatIsEnding() throws {
        var late = input([.journal])
        late.journalMinutes = 30
        late.dayStartMinutes = 240
        let first = try #require(NotificationPlanner.plan(late).first)
        #expect(first.link == "pulse://journal?day=\(friday)")
        #expect(first.fireDate == NotificationPlanner.date(on: friday + 1, minutes: 30, in: zone))
    }

    @Test func bedtimeFallsOnTheEveningBeforeWaking() throws {
        // Without history: 8h need plus 15 minutes to fall asleep, so bed at 22:45 and the reminder at 22:00.
        let plan = NotificationPlanner.plan(input([.bedtime]))
        let first = try #require(plan.first)
        #expect(first.id == "pulse.bedtime.\(friday)")
        #expect(clock(first.fireDate) == 22 * 60)
        #expect(Set(plan.map(\.id)).count == plan.count)
    }

    @Test func bedtimeAcrossTheClockChangeAllowsTheSameHoursOfSleep() throws {
        let plan = NotificationPlanner.plan(input([.bedtime]))
        let night = try #require(plan.first { $0.id == "pulse.bedtime.\(friday + 1)" })
        let wake = NotificationPlanner.date(on: friday + 2, minutes: 7 * 60, in: zone)!
        #expect(wake.timeIntervalSince(night.fireDate) == (480 + 15 + 45) * 60)
        #expect(clock(night.fireDate) == 21 * 60)
    }

    @Test func aBedtimeAfterMidnightStillBelongsToTheNight() throws {
        var late = input([.bedtime], hour: 0)
        late.wakeMinutes = 10 * 60
        late.bedtimeLeadMinutes = 0
        let first = try #require(NotificationPlanner.plan(late).first { $0.id == "pulse.bedtime.\(friday)" })
        #expect(clock(first.fireDate) == 1 * 60 + 45)
    }

    @Test func aSkippedWallClockMovesForward() throws {
        let sunday = friday + 2
        let date = try #require(NotificationPlanner.date(on: sunday, minutes: 2 * 60 + 30, in: zone))
        #expect(clock(date) == 3 * 60)
    }

    @Test func numbersAppearOnlyWhenAllowedAndAlreadyKnown() {
        var summary = DailySummary(day: friday)
        summary.recovery = .available(RecoveryScore(score: 71.4, band: .high, contributions: [], missing: []),
                                      Provenance(algorithm: "t", sourceIDs: [], computedAt: .distantPast, coverage: 1, confidence: .high))
        var early = input([.morning], hour: 6)
        early.history = [summary]
        #expect(NotificationPlanner.plan(early)[0].body == "Open Pulse to see how your night went.")
        early.showsHealthValues = true
        let plan = NotificationPlanner.plan(early)
        #expect(plan[0].body == "Recovery 71.")
        #expect(plan[1].body == "Open Pulse to see how your night went.")
    }

    @Test func demoNotificationsSaySo() {
        var demo = input([.journal])
        demo.isDemo = true
        #expect(NotificationPlanner.plan(demo).allSatisfy { $0.body.hasPrefix("Demo data.") })
    }

    @Test func demoOnlyFiresWhatWasTurnedOnThere() {
        let first = NotificationPlanner.demoKinds(enabled: [.morning, .journal], inherited: [.morning])
        #expect(first.allowed == [.journal])
        let off = NotificationPlanner.demoKinds(enabled: [.journal], inherited: first.inherited)
        #expect(off.inherited.isEmpty)
        #expect(NotificationPlanner.demoKinds(enabled: [.morning], inherited: off.inherited).allowed == [.morning])
    }
}
