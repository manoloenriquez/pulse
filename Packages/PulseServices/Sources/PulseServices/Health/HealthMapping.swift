import Foundation
import PulseCore
import PulseStore

extension HealthRecord {
    func append(to batch: inout ImportBatch, type: HealthRecordType, timeline: TimeZoneTimeline) throws {
        let sourceID = source.dataSource.id
        let zone = timeZoneIdentifier ?? timeline.timeZone(at: start).identifier
        let external = id.uuidString
        switch (type, value) {
        case (.quantity(.heartRate), .quantity(let bpm)):
            batch.heartRate.append(HeartRateSample(timestamp: start, bpm: bpm, sourceID: sourceID,
                                                  origin: .healthKitImport, externalID: external))
        case (.quantity(let kind), .quantity(let value)):
            batch.quantities.append(QuantitySample(id: id, kind: kind, start: start, end: end, value: value,
                                                   sourceID: sourceID, origin: .healthKitImport, externalID: external))
        case (.sleep, .sleep(let stage)):
            batch.segments.append(SleepSegment(externalID: external, stage: stage, start: start, end: end,
                                               sourceID: sourceID, timeZoneIdentifier: zone))
        case (.heartbeatSeries, .beats(let beats)):
            batch.rr += runs(beats, sourceID: sourceID)
        case (.workout, .workout(let details)):
            batch.originals[id] = details.originalID
            batch.workouts.append(Workout(
                id: id, activity: details.activity, title: details.title, start: start, end: end,
                timeZoneIdentifier: zone, pauses: details.pauses(start: start, end: end),
                origin: .imported, sourceID: sourceID, distanceMeters: details.distanceMeters,
                activeEnergyKilocalories: details.activeEnergyKilocalories,
                elevationGainMeters: details.elevationGainMeters, averageHeartRate: details.averageHeartRate,
                maximumHeartRate: details.maximumHeartRate, externalID: external, details: details.details))
        default: throw HealthSyncError.invalidPage
        }
    }

    private func runs(_ beats: [Heartbeat], sourceID: SourceID) -> [RRRun] {
        var runs: [RRRun] = []
        var intervals: [Float] = []
        var first = start
        var previous: TimeInterval?
        func flush() {
            guard !intervals.isEmpty else { return }
            let external = runs.isEmpty ? id.uuidString : "\(id.uuidString).\(runs.count)"
            runs.append(RRRun(start: first, milliseconds: intervals, sourceID: sourceID,
                              origin: .healthKitImport, externalID: external))
            intervals = []
        }
        for beat in beats {
            if let previous, !beat.precededByGap, beat.offset > previous {
                intervals.append(Float((beat.offset - previous) * 1000))
            } else {
                flush()
                first = start.addingTimeInterval(beat.offset)
            }
            previous = beat.offset
        }
        flush()
        return runs
    }
}

extension HealthWorkout {
    func pauses(start: Date, end: Date) -> [DateInterval] {
        var result: [DateInterval] = []
        var paused: Date?
        for event in events + [.resume(end)] {
            switch event {
            case .pause(let date):
                if paused == nil { paused = max(date, start) }
            case .resume(let date):
                if let paused, min(date, end) > paused {
                    result.append(DateInterval(start: paused, end: min(date, end)))
                }
                paused = nil
            }
        }
        return result
    }
}
