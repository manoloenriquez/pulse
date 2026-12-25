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

    /// Start of the oldest workout that came from Apple Health.
    public func firstHealthWorkout() async throws -> Date? {
        try await writer.read { db in
            try Int64.fetchOne(db, sql: "SELECT min(start) FROM workout WHERE origin='imported' AND source LIKE 'healthkit.%'").map(instant)
        }
    }

    public func deleteWorkout(id: UUID) async throws {
        try await write([.workouts]) { tx in
            try tx.markWorkoutAndMatches("id=?", id.uuidString)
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

    /// Notes which Apple Health record holds a workout, or with `nil` that none does.
    /// Changes nothing else, and does nothing if the workout is gone.
    public func markExported(_ id: UUID, as healthKitID: String?) async throws {
        try await write([.workouts]) { tx in
            let found: [Workout] = try tx.db.records("SELECT payload FROM workout WHERE id=?", [id.uuidString])
            guard var workout = found.first else { return }
            workout.exportedHealthKitID = healthKitID
            // `save` keeps a mark that the workout it is given does not know about.
            if healthKitID == nil { try tx.db.execute(sql: "UPDATE workout SET exported=NULL WHERE id=?", arguments: [id.uuidString]) }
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

    /// Which of several records of one workout counts depends on all of them, and they need not touch the same days.
    /// So this also marks what overlaps, and what overlaps that.
    func markWorkoutAndMatches(_ condition: String, _ value: String) throws {
        try markRows(
            """
            WITH RECURSIVE near(id,family,start,end) AS (
              SELECT id,family,start,end FROM workout WHERE \(condition)
              UNION SELECT o.id,o.family,o.start,o.end FROM near n JOIN workout o ON o.origin IN ('tracked','imported')
                AND o.family=n.family AND o.end>n.start AND o.end<n.end+172800000 AND o.start<n.end)
            SELECT start,end FROM near
            """, [value])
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
        let stored: [Workout] = try db.records("SELECT payload FROM workout WHERE id=? AND origin='imported'", [workout.id.uuidString])
        if let stored = stored.first {
            workout.keepEdits(of: stored)
            // Reading a workout again must not recalculate its days when nothing about it changed.
            if workout == stored { return }
        } else {
            (workout.importedActivity, workout.importedTitle) = (workout.activity, workout.title)
        }
        try save(workout)
    }

    func save(_ workout: Workout) throws {
        var workout = workout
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
        // Only `markExported` knows about this. A caller that read the workout before the export must not undo it,
        // or the workout would be sent to Apple Health a second time.
        if workout.exportedHealthKitID == nil {
            workout.exportedHealthKitID = try String.fetchOne(db, sql: "SELECT exported FROM workout WHERE id=?", arguments: [id])
        }
        try markWorkoutAndMatches("id=?", id)
        try db.execute(
            sql: """
                INSERT INTO workout VALUES(?,?,?,?,?,?,?,?,?)
                ON CONFLICT(id) DO UPDATE SET source=excluded.source,start=excluded.start,end=excluded.end,
                origin=excluded.origin,family=excluded.family,external=excluded.external,exported=excluded.exported,payload=excluded.payload
                """,
            arguments: [
                id, workout.sourceID.rawValue, ms(workout.start), ms(workout.end), workout.origin.rawValue,
                workout.activity.family, workout.externalID, workout.exportedHealthKitID, try json(workout),
            ])
        try markWorkoutAndMatches("id=?", id)
    }
}

/// Several apps can report one workout. An import is hidden behind the workout Pulse tracked itself, then behind one from a
/// file the user chose, and otherwise behind the longest import from a source that is switched on. An import that is
/// itself hidden by one of the first two hides nothing: what overlaps only that import was a workout of its own.
let visibleWorkout = """
    (w.origin!='imported' OR NOT EXISTS (
                      SELECT 1 FROM workout t WHERE t.origin IN ('tracked','imported') AND \(isSameWorkout("t", "w"))
                      AND (t.origin='tracked' OR (t.source!=w.source AND
                        (t.source NOT IN \(disabledSources),\(isFile("t")),t.end-t.start,t.id)>(w.source NOT IN \(disabledSources),\(isFile("w")),w.end-w.start,w.id)
                        AND NOT EXISTS (SELECT 1 FROM workout k WHERE \(isSameWorkout("k", "t"))
                          AND (k.origin='tracked' OR (k.origin='imported' AND \(isFile("k"))>\(isFile("t")) AND k.source NOT IN \(disabledSources))))))))
    """

private func isFile(_ row: String) -> String { "(\(row).source LIKE 'file.%')" }

/// Two records share at least 70% of the shorter one. The two days only keep the search short.
private func isSameWorkout(_ a: String, _ b: String) -> String {
    """
    \(a).family=\(b).family AND \(a).end>\(b).start AND \(a).end<\(b).end+172800000 AND \(a).start<\(b).end
    AND 10*(min(\(a).end,\(b).end)-max(\(a).start,\(b).start))>=7*min(\(a).end-\(a).start,\(b).end-\(b).start)
    """
}

let disabledSources = """
    (SELECT j.value FROM settings p, json_each(p.payload,'$.disabled') j WHERE p.key='sourcePriority')
    """

extension PulseDatabase {
    /// Completed sets in chronological order, excluding hidden imports.
    public func sets(in interval: DateInterval) async throws -> [ExerciseSet] {
        try await sets(in: interval, where: visibleWorkout)
    }

    /// Sets that totals use: the same, without the sources the user has switched off.
    public func countedSets(in interval: DateInterval) async throws -> [ExerciseSet] {
        try await sets(in: interval, where: "\(visibleWorkout) AND w.source NOT IN \(disabledSources)")
    }

    private func sets(in interval: DateInterval, where condition: String) async throws -> [ExerciseSet] {
        try await writer.read { db in
            try db.records(
                """
                SELECT s.payload FROM exercise_set s JOIN workout w ON w.id=s.workout
                WHERE s.completed>=? AND s.completed<? AND \(condition) ORDER BY s.completed,s.id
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
