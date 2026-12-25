import Foundation
import PulseCore

public struct Evidence: Sendable, Hashable {
    public let metric: MetricID
    public let value: Double?
    public let baseline: Baseline?
    public let day: LocalDay
    public let text: String
}

public struct Recommendation: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        case unusualChange, lighterDay, trainAsPlanned, recoveryExplanation, strainTarget
        case sleepDebt, bedtime, scoreUnavailable, coverage
    }
    public let kind: Kind
    public let priority: Int
    public let title: String
    public let body: String
    public let evidence: [Evidence]
    public let rule: String
    public var id: String { kind.rawValue }
}

public enum CoachingEngine {
    /// "2h 15m"
    private static func spoken(_ minutes: Double) -> String {
        let total = Int(minutes.rounded()), hours = total / 60, rest = total % 60
        return hours == 0 ? "\(rest)m" : rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }

    public static func recommendations(today: DailySummary, history: [DailySummary], profile: UserProfile,
                                       asOf: Date, timeZone: TimeZone = .gmt, wakeTime: Date? = nil) -> [Recommendation] {
        let prior = history.filter { $0.day < today.day }
        var items = [Recommendation]()
        func evidence(_ metric: MetricID, _ text: String, value: Double? = nil) -> Evidence {
            Evidence(metric: metric, value: (value ?? today.values[metric]).flatMap(finite),
                     baseline: today.baselines[metric], day: today.day, text: text)
        }
        func add(_ kind: Recommendation.Kind, _ priority: Int, _ title: String, _ body: String,
                 _ rule: String, _ evidence: [Evidence]) {
            items.append(.init(kind: kind, priority: priority, title: title, body: body, evidence: evidence, rule: rule))
        }
        let signals: [MetricID] = [.restingHeartRate, .hrvRMSSD, .hrvMorning, .hrvSDNN, .respiratoryRate, .wristTemperature]
        let unusual = signals.compactMap { metric -> Evidence? in
            guard let b = today.baselines[metric], let x = today.values[metric],
                  let z = BaselineBuilder.zScore(x, against: b), abs(z) >= 2 else { return nil }
            return evidence(metric, "Your \(metric.name) was \(z > 0 ? "above" : "below") your usual range.")
        }
        if let first = unusual.first {
            add(.unusualChange, 100, "A change from your usual range",
                "\(first.text) Consider taking it easy. If you feel unwell, speak with a healthcare professional.",
                "A reading is at least two typical spreads from your personal baseline.", unusual)
        }

        if let recovery = today.recovery.value {
            let score = evidence(.recovery, "Your recovery is in the \(recovery.band.rawValue) range.", value: recovery.score)
            if recovery.band == .low {
                add(.lighterDay, 92, "Consider a lighter day", "You could shorten your session or choose an easier pace.",
                    "Your recovery score is below 40.", [score])
            } else if unusual.isEmpty, recovery.band == .high {
                add(.trainAsPlanned, 64, "Keep your plan flexible", "You can train as planned if you feel ready.",
                    "Your recovery is at least 67 and the tracked readings show no unusual change.", [score])
            }
            let yesterday = prior.last(where: { $0.day == today.day - 1 })
            let changes = recovery.contributions.compactMap { current -> (Contribution, Contribution, Double)? in
                guard let before = yesterday?.recovery.value?.contributions.first(where: { $0.metric == current.metric })
                else { return nil }
                return (current, before, current.points - before.points)
            }
            let change = changes.max { abs($0.2) < abs($1.2) }
            let strongest = recovery.contributions.max { abs($0.points) < abs($1.points) }
            let changed = change.flatMap { abs($0.2) >= 0.005 ? $0 : nil }
            if let component = changed?.0 ?? strongest {
                let metric = component.metric
                let label = metric == .sleep ? "sleep sufficiency" : metric.name
                let lag = metric == .trainingLoad ? 1 : 0
                var trace = [score, Evidence(metric: metric, value: component.value, baseline: component.baseline,
                                             day: today.day - lag, text: component.explanation)]
                if let changed {
                    trace.append(.init(metric: metric, value: changed.1.value, baseline: changed.1.baseline,
                                       day: today.day - lag - 1, text: "This was the previous input."))
                }
                let rule = changed != nil ? "This input changed the most in score points among inputs shared with yesterday." :
                    "This input has the largest absolute contribution to your score today."
                let body = changed.map { "Your \(label) contributed \($0.2 > 0 ? "more" : "less") to recovery than yesterday." }
                    ?? component.explanation
                add(.recoveryExplanation, 84, "What shaped your recovery", body, rule, trace)
            }
            if let load = today.load.value, unusual.isEmpty, recovery.band != .low,
               (0...100).contains(load.targetLower), (0...100).contains(load.targetUpper) {
                let range = "\(Int(load.targetLower.rounded())) to \(Int(load.targetUpper.rounded()))"
                add(.strainTarget, 60, "Your strain range", "Use \(range) as a flexible guide for today's strain.",
                    "The range uses your recovery band and a 28-day weighted average of training load.",
                    [score, evidence(.trainingLoad, "Your longer-term training load sets the center.", value: load.chronic)])
            }
        } else if let reason = today.recovery.reason, reason != .notYet {
            var trace = signals.prefix(4).filter { today.values[$0] != nil }.map { evidence($0, "Recorded today.") }
            if trace.isEmpty { trace.append(evidence(.recovery, "You have no usable recovery inputs yet.")) }
            let message: String
            switch reason {
            case .calibrating(let have, let need):
                message = "You have \(have) of \(need) readings needed for your personal baseline."
            case .profileIncomplete: message = "Check the heart rate settings in your profile."
            case .insufficientCoverage: message = "Your recordings have too many gaps for a score."
            default: message = "You need HRV or resting heart rate with a personal baseline to calculate recovery."
            }
            add(.scoreUnavailable, 89, "Recovery is still learning", message,
                "You need enough readings from the same source in your recent history.", trace)
        }

        if let debt = today.sleep.value?.debtMinutes, debt.isFinite, debt >= 60, debt <= 20160 {
            let trace = evidence(.sleepDebt, "Your recent sleep fell short of your goal.", value: debt)
            add(.sleepDebt, 80, "Allow more time for sleep",
                "Your estimated sleep debt is \(spoken(debt)). Try making room for an earlier night.",
                "Your recorded sleep debt is at least an hour.", [trace])
        }

        if let sleep = today.sleep.value, (0..<1440).contains(profile.typicalWakeMinutes),
           let need = SleepPlanner.need(on: today.day + 1, goalMinutes: profile.sleepGoalMinutes, history: prior + [today]) {
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = timeZone
            let next = (today.day + 1).start(in: timeZone)
            let wake = wakeTime ?? calendar.date(bySettingHour: profile.typicalWakeMinutes / 60,
                                                minute: profile.typicalWakeMinutes % 60, second: 0, of: next)
            if let wake, let bed = SleepPlanner.suggestedBedtime(wakeTime: wake, needMinutes: need, history: prior + [today]),
               bed >= asOf {
                let clock = Int(SleepModel.clockMinutes(bed, zone: timeZone))
                let time = String(format: "%02d:%02d", clock / 60, clock % 60)
                var trace = [evidence(.sleepDuration, "Your sleep goal is \(spoken(profile.sleepGoalMinutes)).",
                                      value: sleep.asleepMinutes),
                             evidence(.sleepDebt, "Recent shortfalls can add time.", value: sleep.debtMinutes)]
                if let strain = today.strain.value { trace.append(evidence(.strain, "Today's effort can add time.", value: strain.score)) }
                add(.bedtime, 72, "Plan your bedtime", "Aim for bed around \(time) for your chosen wake time.",
                    "You need about \(spoken(need)) of sleep plus a buffer for time awake.", trace)
            }
        }
        let gap: Double?
        if case .insufficientCoverage(let fraction) = today.strain.reason { gap = fraction }
        else if case .missingInputs(let metrics) = today.strain.reason, metrics.contains(.heartRate) {
            gap = 0
        } else { gap = today.strain.provenance?.coverage }
        if let gap, (0..<0.55).contains(gap) {
            add(.coverage, 77, "Fill gaps in your day", "Check your sensor fit and connection during activity.",
                "You have heart rate readings for less than 55% of the elapsed day.",
                [evidence(.heartRate, "Your sensor covered \(Int(gap * 100))% of the day so far.")])
        }
        return Array(items.sorted { $0.priority > $1.priority }.prefix(5))
    }
}
