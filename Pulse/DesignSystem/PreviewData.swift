import Foundation
import PulseCore

/// Fixtures for Xcode previews only. Never reachable from the running app.
enum PreviewData {
    static let today = LocalDay(ordinal: 20_468)
    static let start = today.start(in: .current)
    static let dayInterval = DateInterval(start: start, duration: 86_400)
    static let heatRange = DayRange(endingAt: today, count: 90)

    static let trend: [ChartPoint] = (0..<30).compactMap { index in
        if index == 11 || index == 12 { return nil }
        let value = 48 + 7 * sin(Double(index) / 3.1) + 3 * cos(Double(index) * 1.7)
        return ChartPoint(date: start.addingTimeInterval(Double(index - 29) * 86_400), value: value, segment: index < 11 ? 0 : 1)
    }

    static let heat: [LocalDay: Double] = Dictionary(uniqueKeysWithValues: heatRange.days.enumerated().compactMap { index, day in
        index % 17 == 5 ? nil : (day, 55 + 30 * sin(Double(index) / 4) + 10 * cos(Double(index) * 2.3))
    })

    static let hrvBaseline = Baseline(metric: .hrvRMSSD, center: 47, lower: 41, upper: 53, count: 41, confidence: .high)
    static let rhrBaseline = Baseline(metric: .restingHeartRate, center: 54, lower: 52, upper: 56, count: 41, confidence: .high)
    static let provenance = Provenance(algorithm: "recovery/1", sourceIDs: [.manual], computedAt: start, coverage: 0.9,
                                       confidence: .high, limitations: ["Not clinically validated."])

    static let contributions = [
        Contribution(metric: .hrvRMSSD, points: 14, weight: 0.45, value: 58, baseline: hrvBaseline, explanation: "58 ms, above your usual 41–53 ms."),
        Contribution(metric: .restingHeartRate, points: 4, weight: 0.2, value: 52, baseline: rhrBaseline, explanation: "52 bpm, at the low end of your usual range."),
        Contribution(metric: .sleep, points: -5, weight: 0.2, value: 0.86, explanation: "You got 86% of the sleep you needed."),
    ]

    static let zones = HeartRateZones(lowerBounds: [121, 134, 147, 160, 174], resting: 54, maximum: 187, isMaximumEstimated: true)

    static let sleep: SleepSession = {
        let begin = start.addingTimeInterval(-3_000)
        let pattern: [(SleepStage, Double)] = [(.awake, 9), (.core, 32), (.deep, 48), (.core, 25), (.rem, 14), (.core, 46), (.deep, 31),
                                               (.core, 28), (.rem, 26), (.awake, 4), (.core, 52), (.rem, 38), (.core, 41), (.awake, 6), (.rem, 29), (.core, 18)]
        var cursor = begin
        let stages = pattern.map { stage, minutes in
            defer { cursor = cursor.addingTimeInterval(minutes * 60) }
            return SleepStageInterval(stage: stage, start: cursor, end: cursor.addingTimeInterval(minutes * 60))
        }
        return SleepSession(start: begin, end: cursor, origin: .imported, sourceID: .healthKitMerged,
                            timeZoneIdentifier: TimeZone.current.identifier, stages: stages, hasInBedTimes: true)
    }()

    static let blocks: [DailyTimeline.Block] = [
        .init(id: "s", kind: .sleep, start: start, end: start.addingTimeInterval(6.6 * 3600), label: "Sleep"),
        .init(id: "w", kind: .workout, start: start.addingTimeInterval(17.5 * 3600), end: start.addingTimeInterval(18.4 * 3600), label: "Run"),
        .init(id: "g", kind: .gap, start: start.addingTimeInterval(12 * 3600), end: start.addingTimeInterval(13.2 * 3600), label: "No data"),
    ]

    static let dayHeartRate: [ChartPoint] = stride(from: 0.0, to: 24, by: 0.2).compactMap { hour in
        guard !(12.0..<13.2).contains(hour) else { return nil }
        let base = hour < 6.6 ? 52.0 : 74, workout = (17.5..<18.4).contains(hour) ? 70.0 : 0
        return ChartPoint(date: start.addingTimeInterval(hour * 3600), value: base + workout + 6 * sin(hour * 5.3), segment: hour < 12 ? 0 : 1)
    }
}
