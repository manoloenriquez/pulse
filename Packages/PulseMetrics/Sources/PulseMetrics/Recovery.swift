import Foundation
import PulseCore

extension MetricID {
    var isHRV: Bool { self == .hrvRMSSD || self == .hrvMorning || self == .hrvSDNN }
    func valid(_ value: Double) -> Bool {
        guard value.isFinite, abs(value) < 1e12 else { return false }
        switch self {
        case .wristTemperature: return true
        case .oxygenSaturation: return value > 0 && value <= 1
        case .heartRate, .restingHeartRate: return value > 0 && value < 1_000
        case .hrvRMSSD, .hrvSDNN, .hrvMorning, .respiratoryRate, .bodyMass, .vo2Max, .sleepDuration:
            return value > 0
        default: return value >= 0
        }
    }

    var name: String {
        switch self {
        case .hrvRMSSD: "overnight HRV"
        case .hrvMorning: "morning HRV"
        case .hrvSDNN: "SDNN"
        case .restingHeartRate: "resting heart rate"
        case .heartRate: "heart rate"
        case .respiratoryRate: "breathing rate"
        case .wristTemperature: "wrist temperature"
        case .trainingLoad: "training load"
        case .sleepDuration: "sleep duration"
        case .sleepConsistency: "sleep consistency"
        case .sleepEfficiency: "sleep efficiency"
        case .sleepDebt: "sleep debt"
        case .napMinutes: "nap time"
        case .activeEnergy: "active energy"
        case .strengthVolume: "strength volume"
        case .workoutMinutes: "workout time"
        case .oxygenSaturation: "oxygen saturation"
        case .bodyMass: "body mass"
        case .vo2Max: "aerobic capacity"
        default: rawValue
        }
    }
}

public enum BaselineBuilder {
    public static func baseline(for metric: MetricID, source: SourceID, on day: LocalDay,
                                history: [DailySummary], asOf: Date) -> Derived<Baseline> {
        let days = metric == .trainingLoad ? 28 : 60
        var observations = [LocalDay: Double]()
        for row in history where row.day < day && row.day >= day - days {
            let selected = row.valueSources[metric] == source ? row.values[metric] : nil
            let impulse = metric == .trainingLoad && source == .derived ? row.strain.value?.trimp : nil
            if let x = row.sourceValues[metric]?[source] ?? selected ?? impulse, metric.valid(x) {
                observations[row.day] = metric.isHRV ? log(x) : x
            }
        }
        let n = observations.count
        let recent = observations.keys.filter { $0 >= day - 14 }.count
        guard n >= 7 else { return .unavailable(.calibrating(have: n, need: 7)) }
        guard recent >= 3 else { return .unavailable(.calibrating(have: recent, need: 3)) }
        let values = Array(observations.values)
        guard let center = Statistics.median(values), let mad = Statistics.mad(values) else {
            return .unavailable(.noData)
        }
        let floor: Double = switch metric {
        case .hrvRMSSD, .hrvSDNN, .hrvMorning: 0.05
        case .restingHeartRate: 1.5
        case .trainingLoad: max(15, 0.15 * center)
        case .wristTemperature: 0.1
        case .respiratoryRate: 0.5
        case .sleepDuration: 15
        case .steps: 500
        default: 1
        }
        let spread = max(floor, 1.4826 * mad)
        func display(_ x: Double) -> Double { metric.isHRV ? exp(x) : x }
        let level: Confidence = n >= 28 ? .high : n >= 14 ? .medium : .low
        let result = Baseline(metric: metric, center: display(center), lower: display(center - spread),
                              upper: display(center + spread), count: n, confidence: level)
        guard result.lower.isFinite, result.upper.isFinite, !metric.isHRV || result.lower > 0 else {
            return .unavailable(.noData)
        }
        return .available(result, provenance("baseline/1", [source], asOf, Double(n) / Double(days), level,
                                           ["Your usual range uses \(n) earlier days with this source."]))
    }

    public static func zScore(_ value: Double, against b: Baseline) -> Double? {
        guard b.metric.valid(value), b.metric.valid(b.center), b.upper > b.center, b.upper.isFinite, b.lower.isFinite else { return nil }
        if b.metric.isHRV { return finite((log(value) - log(b.center)) / (log(b.upper) - log(b.center))) }
        return finite((value - b.center) / (b.upper - b.center))
    }
}

public enum RecoveryModel {
    public static let neutral = transform(0)
    private static func transform(_ z: Double) -> Double { 100 / (1 + exp(-(0.55 + 1.15 * z))) }

    public static func score(today: DailySummary, history: [DailySummary]) -> Derived<RecoveryScore> {
        let hrv: [MetricID] = [.hrvRMSSD, .hrvMorning, .hrvSDNN]
        var inputs = [(metric: MetricID, weight: Double, z: Double, value: Double, baseline: Baseline?)]()
        var missing = [MetricID](), sources = [SourceID]()
        var calibration: UnavailableReason?
        for metric in hrv + [.restingHeartRate] {
            if metric.isHRV, !inputs.isEmpty { continue }
            guard let x = today.values[metric], metric.valid(x), let source = today.valueSources[metric] else { continue }
            let result = BaselineBuilder.baseline(for: metric, source: source, on: today.day,
                                                   history: history, asOf: today.computedAt)
            guard let b = today.baselines[metric] ?? result.value, let z = BaselineBuilder.zScore(x, against: b) else {
                if case .calibrating(let have, let need) = result.reason {
                    if case .calibrating(let old, let target) = calibration, target - old <= need - have { continue }
                    calibration = result.reason
                }
                continue
            }
            inputs.append((metric, metric.isHRV ? 0.45 : 0.20, metric.isHRV ? z : -z, x, b))
            sources.append(source)
        }
        guard !inputs.isEmpty else {
            return .unavailable(calibration ?? .missingInputs(hrv + [.restingHeartRate]))
        }
        if !inputs.contains(where: { $0.metric.isHRV }) { missing.append(.hrvRMSSD) }
        if !inputs.contains(where: { $0.metric == .restingHeartRate }) { missing.append(.restingHeartRate) }
        if let sleep = today.sleep.value, (0...1).contains(sleep.sufficiency) {
            sources += today.sleep.provenance?.sourceIDs ?? []
            inputs.append((.sleep, 0.20, (sleep.sufficiency - 0.9) / 0.1, sleep.sufficiency, nil))
            if let regularity = sleep.consistency, (0...100).contains(regularity) {
                inputs.append((.sleepConsistency, 0.05, (regularity - 75) / 15, regularity, nil))
            } else { missing.append(.sleepConsistency) }
        } else { missing += [.sleep, .sleepConsistency] }

        let yesterday = today.day - 1
        if let prior = history.last(where: { $0.day == yesterday }), let trimp = prior.strain.value?.trimp,
           let b = BaselineBuilder.baseline(for: .trainingLoad, source: .derived, on: yesterday,
                                             history: history, asOf: today.computedAt).value,
           let z = BaselineBuilder.zScore(trimp, against: b) {
            inputs.append((.trainingLoad, 0.10, min(0.5, -z), trimp, b))
            sources += prior.strain.provenance?.sourceIDs ?? []
        } else { missing.append(.trainingLoad) }

        let total = inputs.reduce(0) { $0 + $1.weight }
        let weighted = inputs.map { $0.weight * clamp($0.z, -2.5, 2.5) / total }
        let z = weighted.reduce(0, +)
        let score = transform(z)
        let slope = abs(z) < 1e-6 ? 1.15 * neutral * (1 - neutral / 100) : (score - neutral) / z
        var contributions = [Contribution]()
        for (i, input) in inputs.enumerated() {
            let points = weighted[i] * slope
            let verb = abs(points) < 0.005 ? "had little effect on" : points > 0 ? "raised" : "lowered"
            let label = input.metric == .sleep ? "sleep sufficiency" : input.metric.name
            contributions.append(Contribution(metric: input.metric, points: points, weight: input.weight / total,
                                              value: input.value, baseline: input.baseline,
                                              explanation: "Your \(label) \(verb) your recovery score."))
        }
        // Assign the floating-point residual to the largest term, keeping neutral inputs neutral.
        if let i = contributions.indices.max(by: { abs(contributions[$0].points) < abs(contributions[$1].points) }) {
            let residual = score - neutral - contributions.map(\.points).reduce(0, +)
            contributions[i].points += residual
        }
        let reconciled = neutral + contributions.map(\.points).reduce(0, +)
        let result = RecoveryScore(score: reconciled, band: reconciled < 40 ? .low : reconciled < 67 ? .moderate : .high,
                                   contributions: contributions, missing: missing)
        let limit = min(confidence(total), inputs.compactMap { $0.baseline?.confidence }.min() ?? .low)
        var notes = ["Recovery is an estimate relative to your own history."]
        if !missing.isEmpty { notes.append("Missing inputs were left out and the remaining weights adjusted.") }
        return .available(result, provenance("recovery/1", sources, today.computedAt, total, limit, notes))
    }
}
