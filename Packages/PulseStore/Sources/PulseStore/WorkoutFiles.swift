import Foundation
import GRDB
import PulseCore

/// One workout read from a file, ready to store.
public struct WorkoutImport: Sendable, Hashable {
    /// Two days, longer than nearly every ultramarathon. Beyond that a file has a wrong date.
    public static let maximumDuration: TimeInterval = 48 * 3600

    public var workout: Workout
    /// The file did not say which sport it was, so it may match a workout of any kind.
    public var isActivityKnown: Bool
    public var route: [RoutePoint]
    public var heartRate: [HeartRateSample]
    public var source: DataSource

    public init(workout: Workout, isActivityKnown: Bool, route: [RoutePoint], heartRate: [HeartRateSample], source: DataSource) {
        self.workout = workout
        self.isActivityKnown = isActivityKnown
        self.route = route
        self.heartRate = heartRate
        self.source = source
    }
}

public enum WorkoutImportResult: Sendable, Hashable {
    /// Stored as a workout of its own.
    case added(UUID)
    /// Pulse already had this workout, and the file filled in what it lacked.
    case completed(UUID)
    /// Nothing in the file was new.
    case unchanged(UUID)

    public var workoutID: UUID {
        switch self {
        case .added(let id), .completed(let id), .unchanged(let id): id
        }
    }
}

extension PulseDatabase {
    /// Stores a workout from a file with everything that belongs to it, or nothing at all. Importing a file twice changes nothing.
    public func importFile(_ item: WorkoutImport) async throws -> WorkoutImportResult {
        try await write([.workouts, .samples, .devices]) { tx in
            guard item.workout.end > item.workout.start, item.workout.elapsedDuration <= WorkoutImport.maximumDuration, item.workout.origin == .imported,
                  item.heartRate.allSatisfy({ $0.sourceID == item.source.id }) else { throw StoreError.invalidData }
            try tx.source(item.source)
            let heartRate = try tx.insert(item.heartRate)
            guard var match = try tx.workoutMatching(item) else {
                var workout = item.workout
                (workout.importedActivity, workout.importedTitle) = (workout.activity, workout.title)
                workout.fileSourceID = item.source.id
                try tx.save(workout)
                try tx.append(item.route, to: workout.id)
                return .added(workout.id)
            }
            let before = match
            match.fillGaps(from: item.workout)
            let count = try Int.fetchOne(tx.db, sql: "SELECT count(*) FROM route_point WHERE workout=?", arguments: [match.id.uuidString]) ?? 0
            let addsRoute = count == 0 && !item.route.isEmpty
            guard match != before || addsRoute || heartRate.inserted > 0 else { return .unchanged(match.id) }
            match.fileSourceID = item.source.id
            try tx.save(match)
            if addsRoute { try tx.append(item.route, to: match.id) }
            return .completed(match.id)
        }
    }
}

extension Transaction {
    func exists(_ id: UUID) throws -> Bool {
        try String.fetchOne(db, sql: "SELECT id FROM workout WHERE id=?", arguments: [id.uuidString]) != nil
    }

    /// The workout in the training history that a file describes: the one that shares most time with it.
    fileprivate func workoutMatching(_ item: WorkoutImport) throws -> Workout? {
        let interval = item.workout.interval
        let candidates: [Workout] = try db.records(
            "SELECT w.payload FROM workout w WHERE w.end>? AND w.start<? AND \(visibleWorkout) ORDER BY w.start,w.id",
            [ms(interval.start), ms(interval.end)])
        func shared(_ workout: Workout) -> TimeInterval { workout.interval.intersection(with: interval)?.duration ?? 0 }
        return candidates
            .filter { !item.isActivityKnown || $0.activity == .custom || $0.activity.family == item.workout.activity.family }
            .filter { shared($0) >= 0.7 * min($0.interval.duration, interval.duration) && shared($0) > 0 }
            .max { shared($0) < shared($1) }
    }
}
