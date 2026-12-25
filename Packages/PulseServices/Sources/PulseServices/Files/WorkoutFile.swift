import Foundation
import PulseCore
import PulseStore

public enum WorkoutFileError: Error, Hashable, Sendable {
    /// Not FIT, TCX or GPX, nor a ZIP or gzip archive that holds one.
    case unsupported
    /// The right format, but broken or cut off before anything useful.
    case damaged
    /// Readable, but not a workout: a planned route, a course, settings, or a track without times.
    case noWorkout
    /// Runs for days, which no workout does. Most likely a wrong date.
    case tooLong
    /// Larger than any real workout.
    case tooLarge
}

/// Reads workouts from the files that watches and bike computers export. Knows nothing about where a file came from and
/// changes nothing: `PulseDatabase.importFile` stores the result.
public enum WorkoutFile {
    public struct Contents: Sendable, Hashable {
        /// At least one workout, in the order of time. A file can hold several, such as a triathlon.
        public var workouts: [WorkoutImport]
        /// Files in an archive that could not be read.
        public var unreadable: Int
    }

    /// - Parameter timeZone: Used when the file does not say where it was recorded. Files hardly ever do.
    public static func read(_ data: Data, timeZone: TimeZone) throws(WorkoutFileError) -> Contents {
        guard data.count <= 64 * 1024 * 1024 else { throw .tooLarge }
        let reader = WorkoutReader(timeZone: timeZone)
        try reader.read(Data(data), container: .file)
        guard !reader.items.isEmpty else { throw reader.recognised ? .noWorkout : .unsupported }
        return Contents(workouts: reader.items.sorted { $0.workout.start < $1.workout.start }, unreadable: reader.unreadable)
    }
}

/// The limits apply to the entire import, including every member of an archive or chain.
final class WorkoutReader {
    let timeZone: TimeZone
    let validDates = Date(timeIntervalSince1970: 631_152_000)...Date().addingTimeInterval(86_400)
    var items: [WorkoutImport] = []
    var unreadable = 0
    var recognised = false
    var remainingBytes = 128 * 1024 * 1024
    var remainingRecords = 1_000_000

    init(timeZone: TimeZone) {
        self.timeZone = timeZone
    }

    enum Container { case file, zip, gzip }

    func read(_ data: Data, container: Container) throws(WorkoutFileError) {
        if data.starts(with: [0x50, 0x4B, 3, 4]) || data.starts(with: [0x50, 0x4B, 5, 6]) {
            guard container == .file else { throw .unsupported }
            try readZIP(data)
        } else if data.starts(with: [0x1F, 0x8B]) {
            // Bulk exports may wrap individual recordings in gzip.
            guard container != .gzip else { throw .unsupported }
            try readGzip(data)
        } else if data.dropFirst(8).starts(with: ".FIT".utf8) {
            recognised = true
            try readFIT(Array(data))
        } else {
            try XMLWorkout(reader: self).read(data)
        }
    }
}
