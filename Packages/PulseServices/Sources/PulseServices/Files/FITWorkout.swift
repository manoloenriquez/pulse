import Foundation
import PulseCore

struct FITWorkout {
    var points: [FilePoint] = []
    private var type: Int?
    private var manufacturer: Int?
    private var zone: TimeZone?
    private var sessions: [FITMessage] = []
    private var hasSession = false
    private var timer: [(time: Date, start: Bool)] = []

    mutating func consume(_ message: FITMessage, reader: WorkoutReader) throws(WorkoutFileError) {
        let time = message.date(253, reader: reader)
        switch message.number {
        case 0: // file_id
            type = message.integer(0)
            manufacturer = message.integer(1)
        case 18: // session
            hasSession = true
            guard message.integer(5) != 3, !(32...34).contains(message.integer(6) ?? 0) else { return }
            guard sessions.count < 20 else { throw .tooLarge }
            sessions.append(message)
        case 20: // record
            guard let time else { return }
            let degrees = 180.0 / 2_147_483_648
            points.append(FilePoint(time: time, latitude: message[0].map { $0 * degrees },
                                    longitude: message[1].map { $0 * degrees },
                                    altitude: (message[78] ?? message[2]).map { $0 / 5 - 500 },
                                    speed: (message[73] ?? message[6]).map { $0 / 1000 },
                                    bpm: message[3]))
        case 21: // event
            guard let time, message[0] == 0, let event = message.integer(1) else { return }
            if event == 0 || event == 1 || event == 4 { timer.append((time, event == 0)) }
        case 34: // activity
            if let time, let local = message[5], let utc = message[253], let offset = Int(exactly: local - utc),
               (-43_200...50_400).contains(offset), offset.isMultiple(of: 900),
               reader.timeZone.secondsFromGMT(for: time) != offset, let fixed = TimeZone(secondsFromGMT: offset) {
                zone = TimeZone(identifier: fixed.identifier)
            }
        default: break
        }
    }

    mutating func finish(reader: WorkoutReader, complete: Bool) throws(WorkoutFileError) {
        guard let type else { throw .damaged }
        guard type == 4 else { return }
        if !hasSession { sessions.append(FITMessage(number: 18)) }
        points.sort { $0.time < $1.time }
        sessions.sort { ($0[2] ?? $0[253] ?? 0) < ($1[2] ?? $1[253] ?? 0) }
        let pauses = timerPauses()
        var index = 0, pause = 0
        let before = reader.items.count
        for i in sessions.indices {
            let session = sessions[i]
            let next = i + 1 < sessions.count ? sessions[i + 1].date(2, reader: reader) : nil
            let first = index < points.count ? points[index].time : nil
            guard let start = session.date(2, reader: reader) ?? first else { continue }
            func ending(after milliseconds: Double?) -> Date? {
                guard let milliseconds, milliseconds > 0 else { return nil }
                let date = start.addingTimeInterval(milliseconds / 1000)
                return reader.validDates.contains(date) ? date : nil
            }
            let statedEnd = ending(after: session[7]) ?? session.date(253, reader: reader)
            let last = points.last?.time
            let fallback = last.flatMap { $0 > start ? $0 : nil } ?? ending(after: session[8])
            guard let end = statedEnd ?? next ?? fallback, end > start else { continue }
            while index < points.count && points[index].time < start { index += 1 }
            let lower = index
            while index < points.count && points[index].time <= end && points[index].time < (next ?? .distantFuture) {
                index += 1
            }
            if !complete && lower == index { continue }
            var item = session.recording
            item.zone = zone
            item.brand = .manufacturer(manufacturer)
            while pause < pauses.count && pauses[pause].end <= start { pause += 1 }
            var p = pause
            while p < pauses.count && pauses[p].start < end {
                item.pauses.append(pauses[p])
                p += 1
            }
            try item.save(to: reader, start: start, end: end, points: points[lower..<index])
        }
        if reader.items.count == before && (!complete || !sessions.isEmpty) { throw .damaged }
    }

    private func timerPauses() -> [DateInterval] {
        var stopped: Date?
        var result: [DateInterval] = []
        for event in timer.sorted(by: { $0.time < $1.time }) {
            if event.start {
                if let stopped, event.time > stopped { result.append(DateInterval(start: stopped, end: event.time)) }
                stopped = nil
            } else if stopped == nil {
                stopped = event.time
            }
        }
        return result
    }
}

private extension FITMessage {
    var recording: FileRecording {
        let sport = FileSport.fit(integer(5), integer(6))
        // Calories (11) include resting energy. Averages and maxima that Pulse
        // cannot store still help identify impossible values in a damaged file.
        var item = FileRecording(sport: sport, distance: self[9].map { $0 / 100 }, ascent: self[22],
                                 averageHR: self[16], maximumHR: self[17])
        item.details[.elevationLoss] = self[23]
        if let maximum = self[125] ?? self[15], maximum >= (self[124] ?? self[14] ?? 0) {
            item.details[.maximumSpeed] = maximum / 1000
        }
        item.details[.averagePower] = self[20]
        item.details[.poolLength] = self[44].map { $0 / 100 }
        // Lengths swum, before a count that includes rests at the wall.
        item.details[.lengths] = self[47] ?? self[33]
        item.details[.laps] = self[26]
        item.details[.strokes] = self[10]
        if let whole = self[18], whole <= (self[19] ?? whole) {
            let cadence = whole + (self[92] ?? 0) / 128
            item.details[.averageCadence] = sport.activity.family == "run" ? cadence * 2 : cadence
            item.details[.cyclingCadence] = cadence
            item.details[.strokeRate] = cadence
        }
        return item
    }
}
