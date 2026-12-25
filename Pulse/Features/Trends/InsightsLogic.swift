import Foundation
import PulseCore
import PulseMetrics

/// Ordering and wording for habit associations. Association only: nothing here claims a cause.
nonisolated enum InsightsLogic {
    struct Sections: Sendable {
        var findings: [HabitAssociation] = []
        var inconclusive: [Grouped] = []
        var collecting: [Grouped] = []
        var isEmpty: Bool { findings.isEmpty && inconclusive.isEmpty && collecting.isEmpty }
    }

    /// One habit with the outcomes that share its state.
    struct Grouped: Sendable, Identifiable {
        let question: JournalQuestion
        let items: [HabitAssociation]
        var id: String { question.id }
    }

    static func sections(_ all: [HabitAssociation]) -> Sections {
        var result = Sections()
        result.findings = all.filter { $0.status == .finding }.sorted {
            ($0.adjustedPValue ?? 1, $0.id) < ($1.adjustedPValue ?? 1, $1.id)
        }
        result.inconclusive = grouped(all.filter { $0.status == .inconclusive })
        // A habit that already has a result for some outcome is not also listed as collecting.
        let tested = Set(all.filter { $0.status != .notEnoughYet }.map(\.question.id))
        result.collecting = grouped(all.filter { $0.status == .notEnoughYet && !tested.contains($0.question.id) })
            .sorted { (remaining($0), $0.question.sortOrder) < (remaining($1), $1.question.sortOrder) }
        return result
    }

    private static func grouped(_ items: [HabitAssociation]) -> [Grouped] {
        Dictionary(grouping: items, by: \.question.id).values.compactMap { group in
            group.first.map { Grouped(question: $0.question, items: group.sorted { $0.outcome.rawValue < $1.outcome.rawValue }) }
        }
        .sorted { ($0.question.sortOrder, $0.id) < ($1.question.sortOrder, $1.id) }
    }

    /// Days still needed for the outcome that is closest to being testable.
    static func remaining(_ group: Grouped) -> Int {
        group.items.map { days($0.progress) }.min() ?? 0
    }

    private static func days(_ progress: HabitAssociation.Progress) -> Int {
        max(progress.totalNeeded, progress.yesNeeded + progress.noNeeded)
    }

    static func progress(_ group: Grouped) -> String {
        guard let best = group.items.min(by: { days($0.progress) < days($1.progress) }) else { return "" }
        let progress = best.progress
        let type = group.question.answerType
        let isYesNo = type == .yesNo
        let name = group.question.shortName.lowercased()
        if progress.yesCount + progress.noCount == 0 {
            return "No answered days with a reading yet. It needs \(progress.requiredTotal), with at least \(progress.requiredPerGroup) of each kind."
        }
        let side: [(count: Int, label: String)] = [
            (progress.yesNeeded, isYesNo ? "with \(name)" : type == .time ? "later than usual" : "above your usual"),
            (progress.noNeeded, isYesNo ? "without \(name)" : type == .time ? "earlier than usual" : "below your usual"),
        ].filter { $0.count > 0 }
        func count(_ value: Int, more: String) -> String { "\(value) \(more)\(value == 1 ? "day" : "days")" }
        if progress.totalNeeded > progress.yesNeeded + progress.noNeeded {
            let split = side.map { "\(count($0.count, more: "")) \($0.label)" }.joined(separator: " and ")
            let total = count(progress.totalNeeded, more: "more ")
            return side.isEmpty ? total : "\(total), including at least \(split)"
        }
        // "3 more days without alcohol"
        return side.map { "\(count($0.count, more: "more ")) \($0.label)" }.joined(separator: " and ")
    }

    static func groupNames(_ association: HabitAssociation) -> (first: String, second: String) {
        switch association.question.answerType {
        case .yesNo: ("Yes", "No")
        case .time: ("Later than usual", "Earlier than usual")
        default: ("Above your median", "Below your median")
        }
    }

    /// The finding in one sentence. It states what went together, never what caused what.
    static func headline(_ question: JournalQuestion, outcome: MetricID, isHigher: Bool) -> String {
        let name = question.shortName.lowercased()
        let subject = switch question.answerType {
        case .yesNo: "Days with \(name)"
        case .time: "Days with a later \(name) than usual"
        case .rating: "Days with higher \(name) than usual"
        case .number, .text: "Days with more \(name) than usual"
        }
        let what = switch outcome {
        case .recovery: "recovery"
        case .sleep: "sleep score"
        case .hrvRMSSD: "overnight HRV"
        case .hrvSDNN: "HRV (SDNN)"
        case .hrvMorning: "morning HRV"
        case .restingHeartRate: "resting heart rate"
        default: outcome.rawValue
        }
        return "\(subject) were associated with \(isHigher ? "higher" : "lower") \(what) \(timing(question.moment))."
    }

    static func timing(_ moment: JournalMoment) -> String {
        moment == .morning ? "the same day" : "the next day"
    }
}
