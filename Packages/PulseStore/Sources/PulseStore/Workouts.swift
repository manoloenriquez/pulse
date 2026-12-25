import Foundation
import GRDB
import PulseCore

extension PulseDatabase {
    public func save(workout: Workout) async throws {
        try await write([.workouts]) { try $0.save(workout) }
    }

    /// The training history. Each workout appears once, whatever source it came from.
    /// Duplicate visibility is computed at read time so deleting a tracked entry reveals the import.
    public func workouts(in interval: DateInterval) async throws -> [Workout] {
        try await workouts(in: interval, where: visibleWorkout)
    }

    /// Workouts that calculations use: the same, without the sources the user has switched off.
    public func countedWorkouts(in interval: DateInterval) async throws -> [Workout] {
        try await workouts(in: interval, where: "\(visibleWorkout) AND w.source NOT IN \(disabledSources)")
    }

    private func workouts(in interval: DateInterval, where condition: String) async throws -> [Workout] {
        try await writer.read { db in
            try db.records(
                "SELECT w.payload FROM workout w WHERE w.end>? AND w.start<? AND \(condition) ORDER BY w.start,w.id",
                [ms(interval.start), ms(interval.end)])
        }
    }

    public func workout(id: UUID) async throws -> Workout? {
        try await writer.read { db in
            let items: [Workout] = try db.records("SELECT payload FROM workout WHERE id=?", [id.uuidString])
            return items.first
        }
    }

    public func deleteWorkout(id: UUID) async throws {
        try await write([.workouts]) { tx in
            try tx.markWorkout(id)
            try tx.db.execute(sql: "DELETE FROM workout WHERE id=?", arguments: [id.uuidString])
        }
    }

    /// Replaces the complete ordered set list for a workout.
    public func save(sets: [ExerciseSet], for id: UUID) async throws {
        try await write([.workouts]) { tx in
            try tx.markWorkout(id)
            try tx.replace(sets: sets, for: id)
        }
    }

    /// Stores a workout with everything that belongs to it, or nothing at all.
    /// - Parameters:
    ///   - route: The complete route. Nil leaves the stored one alone.
    ///   - endsActiveSession: Also removes the running session this workout came from.
    public func save(workout: Workout, sets: [ExerciseSet], route: [RoutePoint]?, endsActiveSession: Bool = false) async throws {
        try await write([.workouts]) { tx in
            try tx.save(workout)
            try tx.replace(sets: sets, for: workout.id)
            if let route {
                try tx.db.execute(sql: "DELETE FROM route_point WHERE workout=?", arguments: [workout.id.uuidString])
                try tx.append(route, to: workout.id)
            }
            if endsActiveSession { try tx.db.execute(sql: "DELETE FROM active_session") }
        }
    }

    /// Notes which Apple Health record holds a workout. Changes nothing else, and does nothing if the workout is gone.
    public func markExported(_ id: UUID, as healthKitID: String) async throws {
        try await write([.workouts]) { tx in
            let found: [Workout] = try tx.db.records("SELECT payload FROM workout WHERE id=?", [id.uuidString])
            guard var workout = found.first else { return }
            workout.exportedHealthKitID = healthKitID
            try tx.save(workout)
        }
    }

    public func sets(for id: UUID) async throws -> [ExerciseSet] {
        try await writer.read {
            try $0.records("SELECT payload FROM exercise_set WHERE workout=? ORDER BY position,ordinal", [id.uuidString])
        }
    }

    public func sets(exerciseID: String, limit: Int) async throws -> [ExerciseSet] {
        try await writer.read {
            try $0.records(
                "SELECT payload FROM exercise_set WHERE exercise=? ORDER BY completed DESC LIMIT ?",
                [exerciseID, max(0, limit)])
        }
    }

    public func route(for id: UUID) async throws -> [RoutePoint] {
        try await writer.read {
            try $0.records("SELECT payload FROM route_point WHERE workout=? ORDER BY timestamp", [id.uuidString])
        }
    }

    public func append(route: [RoutePoint], to id: UUID) async throws {
        try await write([.workouts]) { tx in
            try tx.markWorkout(id)
            try tx.append(route, to: id)
        }
    }

    public func exercises() async throws -> [Exercise] {
        try await writer.read { try $0.records("SELECT payload FROM exercise ORDER BY id") }
    }

    public func save(exercise: Exercise) async throws {
        try await write([.workouts]) { tx in
            try tx.db.execute(
                sql: "INSERT OR REPLACE INTO exercise VALUES(?,?)", arguments: [exercise.id, try json(exercise)])
        }
    }

    public func templates() async throws -> [WorkoutTemplate] {
        try await writer.read { try $0.records("SELECT payload FROM workout_template ORDER BY id") }
    }

    public func save(template: WorkoutTemplate) async throws {
        try await write([.workouts]) { tx in
            try tx.db.execute(
                sql: "INSERT OR REPLACE INTO workout_template VALUES(?,?)",
                arguments: [template.id.uuidString, try json(template)])
        }
    }

    public func deleteTemplate(id: UUID) async throws {
        try await write([.workouts]) { tx in
            try tx.db.execute(sql: "DELETE FROM workout_template WHERE id=?", arguments: [id.uuidString])
        }
    }

    /// Announces nothing: the running workout saves itself every few seconds, and no other screen shows it.
    public func saveActiveSession(_ data: Data?) async throws {
        try await write([]) { tx in
            try tx.db.execute(sql: "DELETE FROM active_session")
            if let data { try tx.db.execute(sql: "INSERT INTO active_session VALUES(1,?)", arguments: [data]) }
        }
    }

    public func activeSession() async throws -> Data? {
        try await writer.read { try Data.fetchOne($0, sql: "SELECT data FROM active_session") }
    }
}

extension Transaction {
    func markWorkout(_ id: UUID) throws {
        try markRows("SELECT start,end FROM workout WHERE id=?", [id.uuidString])
    }

    func replace(sets: [ExerciseSet], for id: UUID) throws {
        try db.execute(sql: "DELETE FROM exercise_set WHERE workout=?", arguments: [id.uuidString])
        for item in sets {
            guard item.workoutID == id else { throw StoreError.invalidData }
            try db.execute(
                sql: "INSERT INTO exercise_set VALUES(?,?,?,?,?,?,?)",
                arguments: [
                    item.id.uuidString, id.uuidString, item.exerciseID, item.exerciseOrder, item.setOrder,
                    item.completedAt.map(ms), try json(item),
                ])
            if let date = item.completedAt { try mark(date) }
        }
    }

    func append(_ route: [RoutePoint], to id: UUID) throws {
        for point in route {
            try mark(point.timestamp)
            try db.execute(
                sql: "INSERT OR REPLACE INTO route_point VALUES(?,?,?)",
                arguments: [id.uuidString, ms(point.timestamp), try json(point)])
        }
    }

    /// Another app's workout read again. What the user changed here stays; times and measurements follow the source.
    func saveImported(_ workout: Workout) throws {
        var workout = workout
        let existing: [Workout] = try db.records("SELECT payload FROM workout WHERE id=? AND origin='imported'", [workout.id.uuidString])
        if let existing = existing.first {
            workout.activity = existing.activity
            workout.title = existing.title ?? workout.title
            workout.notes = existing.notes ?? workout.notes
            workout.perceivedExertion = existing.perceivedExertion ?? workout.perceivedExertion
        }
        try save(workout)
    }

    func save(_ workout: Workout) throws {
        let id = workout.id.uuidString
        if workout.origin == .imported, let external = workout.externalID {
            if try String.fetchOne(db, sql: "SELECT id FROM workout WHERE exported=?", arguments: [external]) != nil {
                return
            }
            if let prior = try String.fetchOne(db, sql: "SELECT id FROM workout WHERE external=?", arguments: [external]),
                prior != id
            {
                return
            }
        }
        try markWorkout(workout.id)
        try mark(workout.start, workout.end)
        let family = [.indoorRun, .outdoorRun].contains(workout.activity) ? "run" : workout.activity.rawValue
        try db.execute(
            sql: """
                INSERT INTO workout VALUES(?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET source=excluded.source,start=excluded.start,end=excluded.end,
                origin=excluded.origin,family=excluded.family,external=excluded.external,exported=excluded.exported,payload=excluded.payload
                """,
            arguments: [
                id, workout.sourceID.rawValue, ms(workout.start), ms(workout.end), workout.origin.rawValue,
                family, workout.externalID, workout.exportedHealthKitID, try json(workout),
            ])
    }
}

/// Several apps can report one workout. An import is hidden behind the workout Pulse tracked itself, and otherwise
/// behind the longest import from a source that is switched on. The two days only keep the search short.
private let visibleWorkout = """
    (w.origin!='imported' OR NOT EXISTS (
                      SELECT 1 FROM workout t WHERE t.origin IN ('tracked','imported') AND t.family=w.family
                      AND t.end>w.start AND t.end<w.end+172800000 AND t.start<w.end
                      AND 10*(min(t.end,w.end)-max(t.start,w.start))>=7*min(t.end-t.start,w.end-w.start)
                      AND (t.origin='tracked' OR (t.source!=w.source AND
                        (t.source NOT IN \(disabledSources),t.end-t.start,t.id)>(w.source NOT IN \(disabledSources),w.end-w.start,w.id)))))
    """

private let disabledSources = """
    (SELECT j.value FROM settings p, json_each(p.payload,'$.disabled') j WHERE p.key='sourcePriority')
    """

extension PulseDatabase {
    /// Completed sets in chronological order, excluding hidden imports.
    public func sets(in interval: DateInterval) async throws -> [ExerciseSet] {
        try await writer.read { db in
            try db.records(
                """
                SELECT s.payload FROM exercise_set s JOIN workout w ON w.id=s.workout
                WHERE s.completed>=? AND s.completed<? AND \(visibleWorkout) ORDER BY s.completed,s.id
                """, [ms(interval.start), ms(interval.end)])
        }
    }

    public func allCompletedSets(exerciseID: String) async throws -> [ExerciseSet] {
        try await writer.read { db in
            try db.records(
                """
                SELECT s.payload FROM exercise_set s JOIN workout w ON w.id=s.workout
                WHERE s.exercise=? AND s.completed IS NOT NULL AND \(visibleWorkout) ORDER BY s.completed,s.id
                """, [exerciseID])
        }
    }
}
