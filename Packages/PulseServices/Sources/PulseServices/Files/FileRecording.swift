import Foundation
import PulseCore
import PulseStore

struct FilePoint {
    var time: Date
    var latitude: Double?
    var longitude: Double?
    var altitude: Double?
    var speed: Double?
    var bpm: Double?
    var segment = false
}

struct FileRecording {
    var sport = FileSport()
    var title: String?
    var brand = SourceKind.file
    var zone: TimeZone?
    var distance: Double?
    var ascent: Double?
    var averageHR: Double?
    var maximumHR: Double?
    var details: [WorkoutMetric: Double] = [:]
    var pauses: [DateInterval] = []

    static func heartRate(_ value: Double?) -> Double? {
        value.flatMap { (25...250).contains($0) ? $0 : nil }
    }

    /// Points are already sorted. FIT sessions can share the underlying storage.
    func save(to reader: WorkoutReader, start: Date, end: Date, points: ArraySlice<FilePoint>) throws(WorkoutFileError) {
        let (start, end, points) = try plausible(start, end, points)
        guard end > start else { return }
        guard reader.items.count < 20 else { throw .tooLarge }
        let source = DataSource.file(brand)
        var workout = Workout(activity: sport.activity, title: title ?? sport.title, start: start, end: end,
                              timeZoneIdentifier: (zone ?? reader.timeZone).identifier, origin: .imported, sourceID: source.id,
                              distanceMeters: distance.flatMap { $0 >= 0 ? $0 : nil },
                              elevationGainMeters: ascent.flatMap { $0 >= 0 ? $0 : nil })
        for metric in sport.activity.profile.metrics {
            if let value = details[metric], value > 0 || metric.allowsZero { workout[metric] = value }
        }
        for pause in pauses.sorted(by: { $0.start < $1.start }) {
            let from = max(start, pause.start), to = min(end, pause.end)
            guard to.timeIntervalSince(from) >= 1 else { continue }
            if let last = workout.pauses.last, last.end >= from {
                workout.pauses.removeLast()
                workout.pauses.append(DateInterval(start: last.start, end: max(last.end, to)))
            } else {
                workout.pauses.append(DateInterval(start: from, end: to))
            }
        }

        var route: [RoutePoint] = [], heart: [HeartRateSample] = []
        var pause = 0, segment = false
        for point in points where point.time >= start && point.time <= end {
            let time = point.time
            if let bpm = Self.heartRate(point.bpm), heart.last.map({ time.timeIntervalSince($0.timestamp) >= 1 }) ?? true {
                heart.append(HeartRateSample(timestamp: time, bpm: bpm, sourceID: source.id, origin: .fileImport))
            }
            segment = segment || point.segment
            while pause < workout.pauses.count && time >= workout.pauses[pause].end {
                pause += 1
                segment = true
            }
            guard let lat = point.latitude, let lon = point.longitude,
                  (-90...90).contains(lat), (-180...180).contains(lon), lat != 0 || lon != 0,
                  route.last?.timestamp != time else { continue }
            route.append(RoutePoint(timestamp: time, latitude: lat, longitude: lon, altitude: point.altitude,
                                    horizontalAccuracy: 5, speed: point.speed.flatMap { $0 >= 0 ? $0 : nil },
                                    startsSegment: segment && !route.isEmpty ? true : nil))
            segment = false
        }

        var weighted = 0.0, duration = 0.0
        for i in heart.indices {
            let next = i + 1 < heart.count ? heart[i + 1].timestamp : end
            let weight = min(10, max(1, next.timeIntervalSince(heart[i].timestamp)))
            weighted += heart[i].bpm * weight
            duration += weight
        }
        workout.averageHeartRate = Self.heartRate(averageHR) ?? (duration > 0 ? weighted / duration : nil)
        workout.maximumHeartRate = Self.heartRate(maximumHR) ?? heart.lazy.map(\.bpm).max()
        reader.items.append(WorkoutImport(workout: workout, isActivityKnown: sport.known, route: try thin(route),
                                          heartRate: heart, source: source))
    }

    /// A watch that loses its clock writes single points days away from the rest. Taken at its word, such a file would become
    /// a workout that swallows every other one of those days.
    private func plausible(_ start: Date, _ end: Date, _ points: ArraySlice<FilePoint>) throws(WorkoutFileError) -> (Date, Date, ArraySlice<FilePoint>) {
        let isTooLong = end.timeIntervalSince(start) > WorkoutImport.maximumDuration
        var main = points.prefix(0), from = points.startIndex
        for i in points.indices {
            let next = i + 1
            guard next == points.endIndex || points[next].time.timeIntervalSince(points[i].time) > 12 * 3600 else { continue }
            if next - from > main.count { main = points[from..<next] }
            from = next
        }
        // A real break overnight splits a recording into two large parts, which both stay.
        let isOneRecording = main.count == points.count || Double(main.count) < 0.95 * Double(points.count)
        if !isTooLong, isOneRecording { return (start, end, points) }
        guard main.count * 2 > points.count, let first = main.first?.time, let last = main.last?.time else { throw .damaged }
        guard last.timeIntervalSince(first) <= WorkoutImport.maximumDuration else { throw .tooLarge }
        return (first, last, main)
    }

    private func thin(_ route: [RoutePoint]) throws(WorkoutFileError) -> [RoutePoint] {
        let limit = 20_000
        guard route.count > limit else { return route }
        func required(_ i: Int) -> Bool {
            i == 0 || i == route.count - 1 || route[i].startsSegment == true
        }
        let mandatory = route.indices.count(where: required)
        guard mandatory <= limit else { throw .tooLarge }
        // Reserve the boundaries first, then space the remaining slots over ordinary points.
        let ordinary = route.count - mandatory
        var result: [RoutePoint] = [], remainder = ordinary / 2
        for i in route.indices {
            if !required(i) {
                remainder += limit - mandatory
                guard remainder >= ordinary else { continue }
                remainder -= ordinary
            }
            result.append(route[i])
        }
        return result
    }
}
