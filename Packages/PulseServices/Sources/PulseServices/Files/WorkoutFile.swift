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
    /// Larger than any real workout.
    case tooLarge
}

/// Reads workouts from the files that watches and bike computers export. Knows nothing about where a file came from and
/// changes nothing: `PulseDatabase.importFile` stores the result.
public enum WorkoutFile {
    /// - Parameter timeZone: Used when the file does not say where it was recorded. Files hardly ever do.
    /// - Returns: At least one workout, in the order of time. A file can hold several, such as a triathlon.
    public static func read(_ data: Data, timeZone: TimeZone) throws(WorkoutFileError) -> [WorkoutImport] {
        throw .unsupported
    }
}
