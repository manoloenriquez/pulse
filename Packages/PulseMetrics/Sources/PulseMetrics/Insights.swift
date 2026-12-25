import Foundation
import PulseCore

public struct HabitAssociation: Sendable, Hashable, Identifiable {
    public enum Status: String, Sendable, Hashable { case notEnoughYet, inconclusive, finding }
    public enum Direction: String, Sendable, Hashable { case higher, lower, unchanged }
    public struct Progress: Sendable, Hashable {
        public let yesCount: Int
        public let noCount: Int
        public let requiredPerGroup = 5
        public let requiredTotal = 14
        public var yesNeeded: Int { max(0, requiredPerGroup - yesCount) }
        public var noNeeded: Int { max(0, requiredPerGroup - noCount) }
        public var totalNeeded: Int { max(0, requiredTotal - yesCount - noCount) }
        public var ready: Bool { yesNeeded + noNeeded + totalNeeded == 0 }
    }

    public let question: JournalQuestion
    public let outcome: MetricID
    public let progress: Progress
    public let median: Double?
    public let yesMean: Double?
    public let noMean: Double?
    public let effect: Double?
    public let interval: ClosedRange<Double>?
    public let hedgesG: Double?
    public let pValue: Double?
    public internal(set) var adjustedPValue: Double?
    public let missingDays: Int
    public let confounders: [JournalQuestion]
    public var id: String { "\(question.id).\(outcome.rawValue)" }
    public var yesCount: Int { progress.yesCount }
    public var noCount: Int { progress.noCount }
    public var status: Status {
        guard progress.ready else { return .notEnoughYet }
        guard let adjustedPValue, adjustedPValue <= 0.10 else { return .inconclusive }
        return .finding
    }
    public var direction: Direction? {
        guard let effect else { return nil }
        return effect > 0 ? .higher : effect < 0 ? .lower : .unchanged
    }
    public var sentence: String {
        switch status {
        case .notEnoughYet:
            return "You have \(yesCount) and \(noCount) matching days. You need at least 5 per group and 14 in total."
        case .inconclusive:
            return "There is not enough evidence that \(question.shortName) is associated with a change in your \(outcome.name)."
        case .finding:
            let timing = question.moment == .morning ? "the same day" : "the following day"
            let group = median == nil ? "Answering yes to" : "Above-median entries for"
            let caveat = confounders.isEmpty ? "This does not show cause." : "Other habits also varied together."
            return "\(group) \(question.shortName) was associated with \(effect ?? 0 > 0 ? "higher" : "lower") \(outcome.name) \(timing). \(caveat)"
        }
    }
}

public enum InsightEngine {
    private struct Habit {
        let question: JournalQuestion
        let median: Double?
        let groups: [LocalDay: Bool]
    }

    private static func correlated(_ x: Habit, _ y: Habit, days: [LocalDay]) -> Bool {
        var a = 0.0, b = 0.0, c = 0.0, d = 0.0
        for day in days {
            guard let left = x.groups[day], let right = y.groups[day] else { continue }
            switch (left, right) {
            case (true, true): a += 1
            case (true, false): b += 1
            case (false, true): c += 1
            case (false, false): d += 1
            }
        }
        let denominator = sqrt((a + b) * (c + d) * (a + c) * (b + d))
        return denominator > 0 && abs(a * d - b * c) / denominator >= 0.4
    }

    /// Returns all eligible question/outcome pairs, including progress and inconclusive tests.
    public static func associations(questions: [JournalQuestion], answers: [JournalAnswer], summaries: [DailySummary],
                                    outcomes: [MetricID] = [.recovery, .sleep, .hrvRMSSD, .restingHeartRate]) -> [HabitAssociation] {
        var latest = [String: [LocalDay: JournalAnswer]]()
        for answer in answers {
            if let old = latest[answer.questionID]?[answer.day], old.updatedAt > answer.updatedAt { continue }
            latest[answer.questionID, default: [:]][answer.day] = answer
        }
        var seen = Set<String>()
        let habits = questions.filter { $0.isEnabled && $0.answerType != .text && seen.insert($0.id).inserted }
            .map { q -> Habit in
                let values = (latest[q.id] ?? [:]).compactMapValues { $0.value.numeric.flatMap(finite) }
                let median = q.answerType == .yesNo ? nil : Statistics.median(Array(values.values))
                let groups = values.compactMapValues { value -> Bool? in
                    if let median { return value == median ? nil : value > median }
                    return value == 1
                }
                return Habit(question: q, median: median, groups: groups)
            }
        let rows = Dictionary(summaries.map { ($0.day, $0) }, uniquingKeysWith: { _, new in new })
        let first = (Array(rows.keys) + answers.map(\.day)).min()
        let last = rows.keys.max()
        var results = [HabitAssociation](), tested = [Int](), p = [Double]()
        var seenOutcomes = Set<MetricID>()
        let metrics = outcomes.filter { seenOutcomes.insert($0).inserted }
        for habit in habits {
            let lag = habit.question.moment == .evening ? 1 : 0
            let span = first.flatMap { start in last.map { max(0, $0 - start + 1 - lag) } } ?? 0
            let days = habit.groups.keys.sorted()
            for metric in metrics {
                var yes = [Double](), no = [Double](), matched = [LocalDay]()
                for day in days {
                    guard let x = rows[day + lag]?.values[metric], metric.valid(x) else { continue }
                    matched.append(day)
                    if habit.groups[day] == true { yes.append(x) } else { no.append(x) }
                }
                let progress = HabitAssociation.Progress(yesCount: yes.count, noCount: no.count)
                let welch = progress.ready ? Statistics.welch(yes, no) : nil
                if progress.ready {
                    tested.append(results.count)
                    p.append(welch?.pValue ?? 1)
                }
                let confounders = habits.filter {
                    $0.question.id != habit.question.id && correlated(habit, $0, days: matched)
                }.map(\.question)
                let yesMean = yes.isEmpty ? nil : Statistics.Moments(yes).mean
                let noMean = no.isEmpty ? nil : Statistics.Moments(no).mean
                let effect = yesMean.flatMap { a in noMean.map { a - $0 } }
                results.append(.init(question: habit.question, outcome: metric, progress: progress,
                                     median: habit.median, yesMean: yesMean, noMean: noMean, effect: effect,
                                     interval: welch?.interval, hedgesG: progress.ready ? Statistics.hedgesG(yes, no) : nil,
                                     pValue: welch?.pValue, adjustedPValue: nil, missingDays: max(0, span - matched.count),
                                     confounders: confounders))
            }
        }
        for (i, adjusted) in zip(tested, Statistics.benjaminiHochberg(p)) where results[i].pValue != nil {
            results[i].adjustedPValue = adjusted
        }
        return results
    }
}
