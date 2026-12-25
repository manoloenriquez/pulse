import Foundation
import PulseCore

/// Only keep the current activity and one unfinished GPX track. Some exporters
/// use a new track where another exporter would start a segment.
final class XMLWorkout: NSObject, XMLParserDelegate {
    private let reader: WorkoutReader
    private var problem: WorkoutFileError?
    private var path: [String] = []
    private var text = ""
    private var rootBrand = SourceKind.file
    private var track = Track()
    private var pending = Track()
    private var point = FilePoint(time: .distantPast)
    private var pointDistance: Double?
    private var segment = false
    private var lastTrackEnd: Date?
    private var lapStart: Date?
    private var lapDuration: Double?
    private var lapDistance: Double?
    private var lastLapEnd: Date?
    private var activityStart: Date?
    private var totalDistance: Double? = 0

    private struct Track {
        var recording = FileRecording()
        var key = ""
        var points: [FilePoint] = []
        var completeDistance = true
        var firstDistance: Double?
    }

    init(reader: WorkoutReader) {
        self.reader = reader
    }

    func read(_ data: Data) throws(WorkoutFileError) {
        let start = data.starts(with: [239, 187, 191]) ? 3 : 0
        guard data.dropFirst(start).first(where: { $0 != 9 && $0 != 10 && $0 != 13 && $0 != 32 }) == 60 else { return }
        // Neither format needs a DTD. Reject internal expansion as well as external entities.
        guard !data.contains(0), data.range(of: Data("<!DOCTYPE".utf8)) == nil else { throw .damaged }
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.externalEntityResolvingPolicy = .never
        parser.delegate = self
        let parsed = parser.parse()
        if problem == .unsupported { return }
        if let problem { throw problem }
        guard parsed, parser.parserError == nil, path.isEmpty else { throw .damaged }
        try flush()
    }

    private func date(_ value: String?) -> Date? {
        guard let value, value.utf8.count <= 64,
              let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: value.contains(".")).parse(value),
              reader.validDates.contains(date) else { return nil }
        return date
    }

    private func number(_ value: String?) -> Double? {
        guard let value, value.utf8.count <= 64, let result = Double(value), result.isFinite,
              abs(result) <= 1_000_000_000 else { return nil }
        return result
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String]) {
        guard path.count < 64, name.utf8.count <= 256 else {
            problem = .tooLarge
            parser.abortParsing()
            return
        }
        let key = name.split(separator: ":").last?.lowercased() ?? ""
        let parent = path.last
        path.append(key)
        text = ""
        if path.count == 1 {
            guard key == "gpx" || key == "trainingcenterdatabase" else {
                problem = .unsupported
                parser.abortParsing()
                return
            }
            reader.recognised = true
            let creator = attributes["creator"] ?? attributes["Creator"] ?? ""
            rootBrand = .creator(String(decoding: creator.utf8.prefix(256), as: UTF8.self))
        }
        if key == "trkpt" || key == "trackpoint" || key == "lap" {
            guard reader.remainingRecords > 0 else {
                problem = .tooLarge
                parser.abortParsing()
                return
            }
            reader.remainingRecords -= 1
        }
        if path.first == "gpx" {
            switch (parent, key) {
            case ("gpx", "trk"):
                track = Track()
                track.recording.brand = rootBrand
                segment = false
            case ("trk", "trkseg"): segment = !track.points.isEmpty
            case ("trkseg", "trkpt"):
                point = FilePoint(time: .distantPast, latitude: number(attributes["lat"]), longitude: number(attributes["lon"]))
                pointDistance = nil
            default: break
            }
        } else {
            switch (parent, key) {
            case ("activities", "activity"):
                track = Track()
                track.recording.brand = rootBrand
                switch attributes["Sport"]?.lowercased() {
                case "running": track.recording.sport = .init(activity: .outdoorRun)
                case "biking": track.recording.sport = .init(activity: .cycling)
                default: break
                }
                activityStart = nil
                lastTrackEnd = nil
                lastLapEnd = nil
                totalDistance = 0
            case ("activity", "lap"):
                lapStart = date(attributes["StartTime"])
                lapDuration = nil
                lapDistance = nil
                if let lapStart {
                    activityStart = min(activityStart ?? lapStart, lapStart)
                    if let lastLapEnd { gap(lastLapEnd, lapStart) }
                }
            case ("lap", "track"): segment = true
            case ("track", "trackpoint"): point = FilePoint(time: .distantPast)
            default: break
            }
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        if text.utf8.count < 1024 { text += String(decoding: string.utf8.prefix(1024), as: UTF8.self) }
    }

    func parser(_ parser: XMLParser, foundCDATA data: Data) {
        self.parser(parser, foundCharacters: String(decoding: data.prefix(1024), as: UTF8.self))
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard let key = path.popLast() else { return }
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        text = ""
        do {
            if path.first == "gpx" {
                try gpx(key, value)
            } else if path.first == "trainingcenterdatabase" {
                try tcx(key, value)
            }
        } catch {
            problem = error
            parser.abortParsing()
        }
    }

    private func gpx(_ key: String, _ value: String) throws(WorkoutFileError) {
        if path.contains("trkpt") {
            switch key {
            case "time": point.time = date(value) ?? .distantPast
            case "ele": point.altitude = number(value)
            case "speed": point.speed = number(value)
            case "hr", "heartrate": point.bpm = number(value)
            case "distance", "distancemeters": pointDistance = number(value)
            default: break
            }
        } else if path.last == "trkseg", key == "trkpt" {
            if let distance = pointDistance, distance >= (track.recording.distance ?? 0) {
                if track.firstDistance == nil { track.firstDistance = distance }
                track.recording.distance = distance
            } else {
                track.completeDistance = false
            }
            if point.time == .distantPast { return }
            point.segment = segment
            segment = false
            track.points.append(point)
        } else if path.last == "trk", key == "type" {
            track.key = value.lowercased().filter { $0.isLetter || $0.isNumber }
            track.recording.sport = .gpx(track.key)
        } else if path.last == "trk", key == "name", value.contains(where: \.isLetter),
                  value.count <= 160, date(value) == nil, UUID(uuidString: value) == nil {
            track.recording.title = value
        } else if path.last == "gpx", key == "trk" {
            track.points.sort { $0.time < $1.time }
            guard let first = track.points.first else { return }
            if let previous = pending.points.last, (0...60).contains(first.time.timeIntervalSince(previous.time)),
               pending.recording.sport == track.recording.sport,
               pending.recording.sport.known || pending.key == track.key {
                track.points[0].segment = true
                pending.points.append(contentsOf: track.points)
                if let distance = track.recording.distance, let old = pending.recording.distance,
                   let firstDistance = track.firstDistance, firstDistance == 0 || firstDistance >= old {
                    pending.recording.distance = firstDistance == 0 ? old + distance : distance
                } else {
                    pending.completeDistance = false
                }
                pending.completeDistance = pending.completeDistance && track.completeDistance
            } else {
                try flush()
                pending = track
            }
            track = Track()
        }
    }

    private func flush() throws(WorkoutFileError) {
        guard let start = pending.points.first?.time, let end = pending.points.last?.time else { return }
        if !pending.completeDistance { pending.recording.distance = nil }
        try pending.recording.save(to: reader, start: start, end: end, points: pending.points[...])
        pending = Track()
    }

    private func gap(_ start: Date, _ end: Date) {
        if end.timeIntervalSince(start) >= 1 { track.recording.pauses.append(DateInterval(start: start, end: end)) }
    }

    private func tcx(_ key: String, _ value: String) throws(WorkoutFileError) {
        guard path.contains("activities") else { return }
        if path.contains("trackpoint") {
            switch key {
            case "time": point.time = date(value) ?? .distantPast
            case "latitudedegrees": point.latitude = number(value)
            case "longitudedegrees": point.longitude = number(value)
            case "altitudemeters": point.altitude = number(value)
            case "speed": point.speed = number(value)
            case "value" where path.last == "heartratebpm": point.bpm = number(value)
            default: break
            }
            return
        }
        switch (path.last, key) {
        case ("creator", "name"):
            let brand = SourceKind.creator(value)
            if brand != .file { track.recording.brand = brand }
        case ("track", "trackpoint") where point.time != .distantPast:
            if segment, let lastTrackEnd { gap(lastTrackEnd, point.time) }
            segment = false
            lastTrackEnd = point.time
            track.points.append(point)
        case ("lap", "totaltimeseconds"): lapDuration = number(value)
        case ("lap", "distancemeters"): lapDistance = number(value)
        case ("activity", "lap"):
            if let distance = lapDistance, distance >= 0, let totalDistance {
                self.totalDistance = totalDistance + distance
                track.recording.distance = totalDistance + distance
            } else {
                totalDistance = nil
                track.recording.distance = nil
            }
            if let lapStart, let lapDuration, lapDuration > 0, reader.validDates.contains(lapStart + lapDuration) {
                lastLapEnd = max(lastTrackEnd ?? lapStart, lapStart + lapDuration)
            } else {
                lastLapEnd = lastTrackEnd
            }
        case ("activities", "activity"):
            track.points.sort { $0.time < $1.time }
            guard let start = activityStart ?? track.points.first?.time else { return }
            let end = max(lastLapEnd ?? start, track.points.last?.time ?? start)
            try track.recording.save(to: reader, start: start, end: end, points: track.points[...])
            track = Track()
        default: break
        }
    }
}
