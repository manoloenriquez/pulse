import Foundation
import PulseCore

public struct DailyMetricsEngine: Sendable {
    public init() {}

    public func summarize(_ inputs: DayInputs, history: [DailySummary]) -> DailySummary {
        let earlier = history.filter { $0.day < inputs.day && $0.day >= inputs.day - 60 }
        var row = DailySummary(day: inputs.day, computedAt: inputs.asOf)
        func store(_ metric: MetricID, _ value: Double?, _ source: SourceID = .derived, select: Bool = true) {
            guard let value, metric.valid(value) else { return }
            row.sourceValues[metric, default: [:]][source] = value
            if select {
                row.values[metric] = value
                row.valueSources[metric] = source
            }
        }
        for kind in QuantityKind.allCases {
            guard let metric = MetricID(rawValue: kind.rawValue) else { continue }
            for (source, value) in inputs.quantitiesBySource[kind] ?? [:] {
                store(metric, value, source, select: false)
            }
            if let quantity = inputs.quantities[kind], quantity.sampleCount > 0 {
                store(metric, quantity.value, quantity.sourceID)
            }
        }

        let hr = inputs.minutes
        if !hr.isEmpty {
            let seconds = hr.reduce(0) { $0 + $1.duration }
            let source = Set(hr.map(\.sourceID)).count == 1 ? hr.first?.sourceID : nil
            store(.heartRate, hr.reduce(0) { $0 + $1.average * $1.duration } / seconds, source ?? .derived)
        }
        if let reading = inputs.morningHRV, reading.sampleCount > 0 {
            store(.hrvMorning, reading.value, reading.sourceID)
        }
        if let main = inputs.main {
            if let source = inputs.sleepRR.first?.sourceID,
               let result = HRVAnalyzer.overnight(runs: inputs.sleepRR, sleep: main) {
                for (metric, value) in [(MetricID.hrvRMSSD, Optional(result.rmssd)), (.hrvSDNN, result.sdnn)]
                    where row.sourceValues[metric]?[source] == nil {
                    store(metric, value, source, select: row.values[metric] == nil)
                }
            }
            if let source = inputs.sleepHeartRate.first?.sourceID,
               row.sourceValues[.restingHeartRate]?[source] == nil {
                let estimate = RestingHeartRate.estimate(buckets: inputs.sleepHeartRate, sleep: main)
                store(.restingHeartRate, estimate, source, select: row.values[.restingHeartRate] == nil)
            }
            store(.sleepDuration, main.asleepDuration.map { $0 / 60 }, main.sourceID)
        }
        if !inputs.naps.isEmpty {
            store(.napMinutes, inputs.naps.compactMap(\.asleepDuration).reduce(0, +) / 60)
        }
        row.sleep = SleepModel.evaluate(inputs, history: earlier)
        if let sleep = row.sleep.value {
            store(.sleep, sleep.score)
            store(.sleepEfficiency, sleep.efficiency)
            store(.sleepConsistency, sleep.consistency)
            store(.sleepDebt, sleep.debtMinutes)
        }

        let elapsed = DateInterval(start: inputs.interval.start, end: inputs.end)
        let workouts = inputs.workouts.filter { $0.start < elapsed.end && $0.end > elapsed.start }
        if !workouts.isEmpty {
            let seconds = workouts.reduce(0.0) { sum, workout in
                guard let span = elapsed.intersection(with: workout.interval) else { return sum }
                return sum + max(0, span.duration - overlap(span, union(workout.pauses)))
            }
            store(.workoutMinutes, seconds / 60)
        } else if let minutes = inputs.quantities[.exerciseMinutes], minutes.sampleCount > 0 {
            store(.workoutMinutes, minutes.value, minutes.sourceID)
        }
        let sets = inputs.sets.filter {
            guard let date = $0.completedAt else { return false }
            return date >= elapsed.start && date < inputs.interval.end && date <= elapsed.end
                && StrengthMath.working($0) && $0.weightKilograms != nil
        }
        if !sets.isEmpty { store(.strengthVolume, StrengthMath.volume(sets: sets)) }

        func baseline(_ metric: MetricID, _ source: SourceID) -> Baseline? {
            BaselineBuilder.baseline(for: metric, source: source, on: inputs.day,
                                     history: earlier, asOf: inputs.asOf).value
        }
        var restSource: SourceID?
        for metric: MetricID in [.hrvRMSSD, .hrvMorning, .hrvSDNN, .restingHeartRate, .respiratoryRate,
                                 .wristTemperature, .steps, .sleepDuration, .trainingLoad] {
            let source = metric == .trainingLoad ? .derived :
                row.valueSources[metric] ?? earlier.reversed().lazy.compactMap { $0.valueSources[metric] }.first
            if let source, let b = baseline(metric, source) {
                row.baselines[metric] = b
                if metric == .restingHeartRate { restSource = source }
            }
        }
        row.recovery = RecoveryModel.score(today: row, history: earlier)
        if inputs.inProgress, row.sleep.reason == .notYet, case .missingInputs = row.recovery.reason {
            row.recovery = .unavailable(.notYet)
        }
        if case .available(let score, var meta) = row.recovery {
            if score.contributions.contains(where: { $0.metric == .restingHeartRate }),
               inputs.quantities[.restingHeartRate]?.value != row.values[.restingHeartRate] {
                meta.limitations.append("Your resting heart rate was estimated from sleep recordings.")
            }
            if let metric = score.contributions.first(where: { $0.metric.isHRV && $0.metric != .hrvMorning })?.metric,
               let kind = QuantityKind(rawValue: metric.rawValue), inputs.quantities[kind]?.value != row.values[metric] {
                meta.limitations.append("Your HRV uses usable five-minute windows during sleep.")
            }
            row.recovery = .available(score, meta)
        }
        store(.recovery, row.recovery.value?.score)
        let rest = row.values[.restingHeartRate] ?? row.baselines[.restingHeartRate]?.center
        restSource = row.valueSources[.restingHeartRate] ?? restSource ?? (inputs.profile.manualRestingHeartRate == nil ? nil : .manual)
        let zones = HeartRateZoneModel.zones(profile: inputs.profile, restingHeartRate: rest, on: inputs.asOf)
        row.strain = StrainModel.daily(inputs, zones: zones, restingSource: restSource)
        let daytimeBaseline = inputs.daytimeRR.first.flatMap { baseline(.hrvRMSSD, $0.sourceID) }
        row.stress = StressModel.evaluate(inputs, zones: zones, baselineRMSSD: daytimeBaseline?.center, restingSource: restSource)
        if rest == nil && inputs.profile.manualRestingHeartRate == nil {
            if row.strain.reason == .profileIncomplete { row.strain = .unavailable(.missingInputs([.restingHeartRate])) }
            if row.stress.reason == .profileIncomplete { row.stress = .unavailable(.missingInputs([.restingHeartRate])) }
        }
        store(.strain, row.strain.value?.score)
        store(.trainingLoad, row.strain.value?.trimp)
        store(.stress, row.stress.value?.level)
        row.load = TrainingLoadModel.load(today: row, history: earlier)
        row.energy = EnergyModel.evaluate(inputs, today: row, yesterday: earlier.last, zones: zones)
        store(.energy, row.energy.value?.level)
        return row
    }
}
