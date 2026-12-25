import Foundation
import PulseCore

extension DayInputs {
    var sleeping: [DateInterval] { union(asleepIntervals + completedSleep.map(\.interval)) }
}

public enum StressModel {
    public static func evaluate(_ day: DayInputs, zones: HeartRateZones?, baselineRMSSD: Double?,
                                restingSource: SourceID? = nil) -> Derived<StressEstimate> {
        let minutes = day.minutes
        guard !minutes.isEmpty else { return .unavailable(day.inProgress ? .notYet : .missingInputs([.heartRate])) }
        guard let zones, zones.maximum > zones.resting, zones.maximum.isFinite, zones.resting > 0 else {
            return .unavailable(.profileIncomplete)
        }
        let duration = day.end.timeIntervalSince(day.interval.start)
        guard duration >= 7200, duration < 1e7 else { return .unavailable(day.absent) }
        let count = Int(duration / 900)
        let span = DateInterval(start: day.interval.start, end: day.end)
        let active = union(day.activeIntervals + day.workouts.map {
            DateInterval(start: $0.start, end: max($0.start, $0.end).addingTimeInterval(1800))
        })
        let asleep = day.sleeping
        let buckets = Dictionary(grouping: minutes) { Int($0.start.timeIntervalSince(span.start) / 900) }
        let rr = baselineRMSSD == nil ? [:] : HRVAnalyzer.readings(day.daytimeRR, interval: span, width: 900)
        var windows = [StressEstimate.Window](), sources = [SourceID]()
        var withRR = 0, excluded = 0.0, measured = 0.0
        for i in 0..<count {
            let window = DateInterval(start: span.start.addingTimeInterval(Double(i) * 900), duration: 900)
            if overlap(window, asleep) > 0 { continue }
            let data = buckets[i] ?? []
            if overlap(window, active) > 0 || data.contains(where: {
                ($0.average - zones.resting) / (zones.maximum - zones.resting) > 0.30
            }) { excluded += 15; continue }
            let seconds = data.reduce(0) { $0 + $1.duration }
            guard seconds >= 480 else { continue }
            let mean = data.reduce(0) { $0 + $1.average * $1.duration } / seconds
            var level = 100 * clamp((mean - zones.resting - 5) / 35)
            if let b = baselineRMSSD, b > 0, b.isFinite, let r = rr[i], let source = day.daytimeRR.first?.sourceID {
                level = 0.6 * level + 40 * clamp(1 - r.rmssd / b)
                withRR += 1
                sources.append(source)
            }
            measured += seconds
            sources += data.map(\.sourceID)
            windows.append(.init(start: window.start, end: window.end, level: level))
        }
        let coverage = clamp(Double(windows.count) / Double(count))
        guard windows.count >= 8 else {
            if day.inProgress, duration - overlap(span, asleep) < 7200 { return .unavailable(.notYet) }
            return .unavailable(.insufficientCoverage(fraction: coverage))
        }
        let mean = windows.reduce(0) { $0 + $1.level } / Double(windows.count)
        let value = StressEstimate(level: mean, band: mean < 33 ? .low : mean < 67 ? .moderate : .high,
                                   windows: windows, excludedActiveMinutes: excluded)
        var notes = ["This estimates physical arousal. It cannot tell how you feel."]
        if withRR < windows.count { notes.append("Some windows use heart rate alone.") }
        if let restingSource { sources.append(restingSource) }
        let limit = withRR == windows.count ? confidence(measured / duration) : .low
        return .available(value, provenance("stress/1", sources, day.asOf, coverage, limit, notes))
    }
}

/// Move forward through disjoint sleep intervals as the timeline advances.
private struct SleepCursor {
    let spans: [DateInterval]
    var index = 0

    mutating func asleepSeconds(in span: DateInterval) -> Double {
        while index < spans.count && spans[index].end <= span.start { index += 1 }
        var i = index, total = 0.0
        while i < spans.count && spans[i].start < span.end {
            total += max(0, min(spans[i].end, span.end).timeIntervalSince(max(spans[i].start, span.start)))
            i += 1
        }
        return total
    }
}

public enum EnergyModel {
    public static func evaluate(_ day: DayInputs, today: DailySummary, yesterday: DailySummary?,
                                zones: HeartRateZones?) -> Derived<EnergyEstimate> {
        var inputs = [(MetricID, Double, Double, String)]()
        var sources = [SourceID]()
        if let recovery = today.recovery.value, (0...100).contains(recovery.score) {
            inputs.append((.recovery, recovery.score, 0.5, "Your recovery helps set your starting level."))
            sources += today.recovery.provenance?.sourceIDs ?? []
        }
        if let sleep = today.sleep.value, (0...1).contains(sleep.sufficiency) {
            inputs.append((.sleep, 100 * sleep.sufficiency, 0.35, "Your main sleep counts toward your starting level."))
            sources += today.sleep.provenance?.sourceIDs ?? []
        }
        guard !inputs.isEmpty else {
            return .unavailable(day.inProgress ? .notYet : .missingInputs([.recovery, .sleep]))
        }
        if let yesterday, yesterday.day == day.day - 1, let closing = yesterday.energy.value?.level,
           (0...100).contains(closing) {
            inputs.append((.energy, closing, 0.15, "Some of yesterday's closing level carries over."))
            sources += yesterday.energy.provenance?.sourceIDs ?? []
        }
        let weight = inputs.reduce(0) { $0 + $1.2 }
        var contributions = inputs.map { metric, value, share, text in
            Contribution(metric: metric, points: value * share / weight, weight: share / weight,
                         value: value, explanation: text)
        }
        var level = clamp(contributions.reduce(0) { $0 + $1.points }, 0, 100)
        func display(_ x: Double) -> Double { 5 * (x / 5).rounded() }
        let start = display(level)
        var cursor = max(day.interval.start, today.sleep.value?.wakeTime ?? day.interval.start)
        guard cursor <= day.end, day.end.timeIntervalSince(cursor) < 1e7 else { return .unavailable(.notYet) }
        var curve = [EnergyEstimate.Point(time: cursor, level: start)]
        var sleepCursor = SleepCursor(spans: day.sleeping)
        let naps = day.naps.filter { $0.start >= cursor && $0.end > $0.start }
        let buckets = day.minutes
        var index = 0, impulse = 0.0, awake = 0.0, recharge = 0.0
        while cursor < day.end {
            let step = DateInterval(start: cursor, end: min(cursor.addingTimeInterval(60), day.end))
            let sleeping = sleepCursor.asleepSeconds(in: step)
            let hours = max(0, step.duration - sleeping) / 3600
            var gain = 0.0, cost = 0.0
            for nap in naps {
                guard let seconds = nap.asleepDuration, let part = step.intersection(with: nap.interval) else { continue }
                gain += part.duration * clamp(seconds / nap.interval.duration) * 12 / 3600
            }
            while index < buckets.count, buckets[index].end <= cursor { index += 1 }
            var j = index
            while let zones, j < buckets.count, buckets[j].start < step.end {
                let b = buckets[j]
                if hours > 0, let span = step.intersection(with: DateInterval(start: b.start, duration: b.duration)) {
                    let x = (b.average - zones.resting) / (zones.maximum - zones.resting)
                    let resting = sleeping > 0 ? sleepCursor.asleepSeconds(in: span) : 0
                    cost += StrainModel.trimp(reserveFraction: x, minutes: (span.duration - resting) / 60,
                                              sex: day.profile.sex)
                }
                j += 1
            }
            awake += hours
            impulse += cost
            recharge += gain
            level = clamp(level - 2.0 * hours - 0.20 * cost + gain, 0, 100)
            cursor = step.end
            if cursor == day.end || curve.last?.level != display(level) {
                curve.append(.init(time: cursor, level: display(level)))
            }
        }
        contributions.append(.init(metric: .energy, points: -2.0 * awake, weight: 0, value: awake,
                                   explanation: "Time awake gradually lowers your level."))
        if zones != nil, !buckets.isEmpty {
            sources += buckets.map(\.sourceID)
            sources += today.strain.provenance?.sourceIDs ?? []
            contributions.append(.init(metric: .strain, points: -0.20 * impulse, weight: 0, value: impulse,
                                       explanation: "Recorded exertion uses energy."))
        }
        if recharge > 0 {
            sources += naps.map(\.sourceID)
            contributions.append(.init(metric: .napMinutes, points: recharge, weight: 0, value: recharge * 5,
                                       explanation: "Your naps add energy after waking."))
        }
        let estimate = EnergyEstimate(level: display(level), startingLevel: start, curve: curve, contributions: contributions)
        var notes = ["Energy is a rough estimate in steps of five. Gaps can hide exertion."]
        if zones == nil || buckets.isEmpty { notes.append("Only time awake and naps adjust your starting level.") }
        if today.sleep.value == nil { notes.append("Without a wake time, the curve starts when the day does.") }
        let startingConfidence = [today.recovery.provenance?.confidence, today.sleep.provenance?.confidence]
            .compactMap { $0 }.min() ?? .low
        let limit = min(confidence(weight), today.strain.provenance?.confidence ?? .low, startingConfidence, .medium)
        return .available(estimate, provenance("energy/1", sources, day.asOf, weight, limit, notes))
    }
}
