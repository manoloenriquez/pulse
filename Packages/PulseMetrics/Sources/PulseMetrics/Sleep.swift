import Foundation
import PulseCore

public enum SleepPlanner {
    public struct Debt: Hashable, Sendable {
        public let minutes: Double?
        public let missingNights: Int
    }

    public static func debt(through day: LocalDay, goalMinutes: Double, summaries: [DailySummary]) -> Debt {
        var nights = [LocalDay: Double]()
        if goalMinutes > 0, goalMinutes <= 1440 {
            for row in summaries where row.day <= day && row.day > day - 14 {
                guard let sleep = row.sleep.value, sleep.asleepMinutes.isFinite, sleep.asleepMinutes > 0,
                      sleep.napMinutes.isFinite, sleep.napMinutes >= 0 else { continue }
                nights[row.day] = max(0, goalMinutes - sleep.asleepMinutes - sleep.napMinutes)
            }
        }
        var minutes = 0.0
        for age in 0..<14 {
            if let shortfall = nights[day - age] { minutes += shortfall * pow(0.9, Double(age)) }
        }
        return Debt(minutes: nights.isEmpty ? nil : minutes, missingNights: 14 - nights.count)
    }

    public static func need(on day: LocalDay, goalMinutes: Double, history: [DailySummary]) -> Double? {
        guard goalMinutes > 0, goalMinutes <= 1440 else { return nil }
        let debt = debt(through: day - 1, goalMinutes: goalMinutes, summaries: history)
        var need = goalMinutes
        if let minutes = debt.minutes { need += min(60, minutes / 7) }
        if let strain = history.last(where: { $0.day == day - 1 })?.strain.value?.score,
           (0...100).contains(strain) { need += min(30, 0.3 * strain) }
        return need
    }

    public static func consistency(through day: LocalDay, summaries: [DailySummary]) -> Double? {
        let nights = summaries.filter { $0.day > day - 14 && $0.day <= day }.compactMap(\.sleep.value)
        guard nights.count >= 5,
              let bedtime = Statistics.circularSD(nights.map(\.bedtimeLocalMinutes)),
              let wake = Statistics.circularSD(nights.map(\.wakeLocalMinutes)) else { return nil }
        let sd = (bedtime + wake) / 2
        return 100 * exp(-pow(sd / 85, 2))
    }

    public static func suggestedBedtime(wakeTime: Date, needMinutes: Double, history: [DailySummary]) -> Date? {
        guard needMinutes > 0, needMinutes <= 1530, wakeTime.timeIntervalSince1970.isFinite else { return nil }
        let efficiencies = history.compactMap(\.sleep.value).filter { $0.wakeTime < wakeTime }
            .compactMap(\.efficiency).filter { $0 > 0 && $0 <= 1 }
        let buffer = Statistics.median(Array(efficiencies.suffix(14))).map { min(90, needMinutes * (1 / $0 - 1)) } ?? 15
        return wakeTime.addingTimeInterval(-(needMinutes + buffer) * 60)
    }
}

public enum SleepModel {
    static func clockMinutes(_ date: Date, zone: TimeZone) -> Double {
        let seconds = date.timeIntervalSince1970 + Double(zone.secondsFromGMT(for: date))
        return (seconds - floor(seconds / 86400) * 86400) / 60
    }

    public static func evaluate(_ day: DayInputs, history: [DailySummary]) -> Derived<SleepSummary> {
        guard let main = day.main, let seconds = main.asleepDuration, seconds.isFinite, seconds > 0 else {
            if day.completedSleep.contains(where: { !$0.isNap }) {
                return .unavailable(.missingInputs([.sleepDuration]))
            }
            return .unavailable(day.absent)
        }
        let goal = day.profile.sleepGoalMinutes
        guard let need = SleepPlanner.need(on: day.day, goalMinutes: goal, history: history) else {
            return .unavailable(.profileIncomplete)
        }
        let naps = day.naps
        let totalNaps = naps.compactMap(\.asleepDuration).reduce(0, +) / 60
        let asleep = seconds / 60
        let timeInBed = main.hasInBedTimes ? main.interval.duration / 60 : nil
        let efficiency = timeInBed.map { clamp(asleep / $0) }
        let zone = TimeZone(identifier: main.timeZoneIdentifier) ?? day.timeZone
        let stages = SleepStage.allCases.filter { $0.isAsleep && main.duration(of: $0) > 0 }
        let stageMinutes = Dictionary(uniqueKeysWithValues: stages.map { ($0.rawValue, main.duration(of: $0) / 60) })
        let awake = main.reportedAwakeMinutes ?? (main.stages.contains { $0.stage == .awake }
                                                 ? main.duration(of: .awake) / 60 : nil)
        guard totalNaps.isFinite, main.interval.duration.isFinite, awake?.isFinite != false,
              stageMinutes.values.allSatisfy(\.isFinite) else { return .unavailable(.noData) }
        let sufficiency = clamp(asleep / need)
        var result = SleepSummary(asleepMinutes: asleep, napMinutes: totalNaps, inBedMinutes: timeInBed,
                                  efficiency: efficiency, awakeMinutes: awake, stageMinutes: main.hasStages ? stageMinutes : nil,
                                  bedtime: main.start, wakeTime: main.end, needMinutes: need, sufficiency: sufficiency,
                                  bedtimeLocalMinutes: clockMinutes(main.start, zone: zone),
                                  wakeLocalMinutes: clockMinutes(main.end, zone: zone), debtMinutes: 0, consistency: nil,
                                  score: 0, origin: main.origin, sessionIDs: [main.id] + naps.map(\.id))
        let prior = history.filter { $0.day < day.day && $0.day >= day.day - 14 }
        let sources = [main.sourceID] + naps.map(\.sourceID) + prior.flatMap { $0.sleep.provenance?.sourceIDs ?? [] }
            + (prior.last(where: { $0.day == day.day - 1 })?.strain.provenance?.sourceIDs ?? [])
        var meta = provenance("sleep/1", sources, day.asOf, 1, .high, [])
        let rows = prior + [DailySummary(day: day.day, sleep: .available(result, meta), computedAt: day.asOf)]
        let debt = SleepPlanner.debt(through: day.day, goalMinutes: goal, summaries: rows)
        guard let minutes = debt.minutes else { return .unavailable(.noData) }
        result.debtMinutes = minutes
        result.consistency = SleepPlanner.consistency(through: day.day, summaries: rows)
        var weighted = 0.70 * sufficiency
        var weight = 0.70
        if let efficiency { weighted += 0.15 * efficiency; weight += 0.15 }
        else { meta.limitations.append("Time in bed was unavailable, so efficiency was left out.") }
        if let regularity = result.consistency { weighted += 0.15 * regularity / 100; weight += 0.15 }
        else { meta.limitations.append("Consistency needs five nights in the past two weeks.") }
        if debt.missingNights > 0 { meta.limitations.append("Sleep debt skips \(debt.missingNights) missing nights.") }
        if main.origin == .manual { meta.limitations.append("Sleep duration uses your entry.") }
        if main.isEstimated { meta.limitations.append("Sleep times are estimated from heart rate. Lying still while awake can count as sleep.") }
        result.score = 100 * clamp(weighted / weight)
        meta.coverage = weight
        meta.confidence = min(confidence(weight), main.origin == .manual || main.isEstimated ? .low : debt.missingNights > 0 ? .medium : .high)
        return .available(result, meta)
    }
}
