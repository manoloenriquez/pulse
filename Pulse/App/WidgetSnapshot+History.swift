import Foundation
import PulseCore
import PulseMetrics

extension WidgetSnapshot {
    init(history: HistoryStore, isDemo: Bool, showsOnLockScreen: Bool) {
        let day = history.today
        let summary = history.summary(for: day)
        let recovery = summary?.recovery
        let sleep = summary?.sleep
        let strain = summary?.strain
        let target = summary?.load.value.map { $0.targetLower.rounded()...max($0.targetLower, $0.targetUpper).rounded() }
        let baseline = summary?.baselines[.recovery]

        self.init(
            day: day.description, expiresAt: history.todayEnds, updatedAt: history.currentDate, isDemo: isDemo, showsOnLockScreen: showsOnLockScreen,
            recovery: Score(value: recovery?.value?.score.rounded(),
                            note: recovery?.value.map { $0.band.recoveryTitle } ?? recovery?.reason?.shortText ?? "No data yet",
                            lower: baseline?.lower, upper: baseline?.upper),
            sleep: Score(value: sleep?.value?.score.rounded(),
                         note: sleep?.value.map {
                             "\(MetricFormatter.duration(minutes: $0.asleepMinutes)) of \(MetricFormatter.duration(minutes: $0.needMinutes))"
                         } ?? "No sleep recorded"),
            sleepDuration: sleep?.value.map { MetricFormatter.duration(minutes: $0.asleepMinutes) },
            strain: Score(value: strain?.value?.score.rounded(),
                          note: target.map { "Guide \(Int($0.lowerBound))–\(Int($0.upperBound))" } ?? strain?.reason?.shortText ?? "Building up"),
            strainTarget: target,
            recommendation: Coach.recommendations(history: history).first?.title ?? "Nothing unusual today.")
    }
}

extension ScoreBand {
    var recoveryTitle: String {
        switch self {
        case .low: "Below your normal"
        case .moderate: "Around your normal"
        case .high: "Above your normal"
        }
    }
}

/// The deterministic coaching engine, fed from the loaded history.
enum Coach {
    static func recommendations(history: HistoryStore, day: LocalDay? = nil) -> [Recommendation] {
        let day = day ?? history.today
        guard let summary = history.summary(for: day) else { return [] }
        let isToday = day == history.today
        let interval = history.timeline.interval(for: day)
        let items = CoachingEngine.recommendations(
            today: summary, history: history.recent, profile: history.profile,
            asOf: isToday ? history.currentDate : interval.end, timeZone: history.timeline.timeZone(at: interval.start))
        // The Tonight section shows the bedtime with its own controls.
        return items.filter { $0.kind != .bedtime }.sorted { rank($0, history.profile.goals) > rank($1, history.profile.goals) }
    }

    /// Goals decide what comes first among suggestions of similar weight. Warnings always stay on top.
    private static func rank(_ item: Recommendation, _ goals: Set<FitnessGoal>) -> Int {
        let boost = switch item.kind {
        case .sleepDebt: goals.contains(.sleepBetter) ? 11 : 0
        case .strainTarget, .trainAsPlanned: goals.isDisjoint(with: [.buildFitness, .buildStrength]) ? 0 : 22
        case .lighterDay: goals.isDisjoint(with: [.returnToTraining, .manageStress]) ? 0 : 6
        default: 0
        }
        return item.priority + boost
    }
}
