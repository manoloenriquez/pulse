import Foundation
import GRDB

/// Opening a newer database never initiates a downgrade.
public enum StoreError: Error, Equatable {
    case newerSchema, invalidBackup, invalidData, invalidDestination
    /// A backup made in the demo. Simulated records must never replace real ones.
    case demoBackup
}

enum Schema {
    static func validate(_ db: Database, complete: Bool = false) throws {
        let version = try Int.fetchOne(db, sql: "PRAGMA user_version") ?? 0
        let applied = try migrator.appliedIdentifiers(db)
        guard version <= 1, applied.isSubset(of: ["v1"]) else { throw StoreError.newerSchema }
        if complete || version == 1 || applied.contains("v1") {
            guard version == 1, applied.contains("v1") else { throw StoreError.invalidBackup }
        }
    }

    static var migrator: DatabaseMigrator {
        var result = DatabaseMigrator()
        result.registerMigration("v1") { db in
            // Canonicalize the original preferences table, including its constraints.
            let legacy = try db.tableExists("settings")
            if legacy { try db.execute(sql: "ALTER TABLE settings RENAME TO settings_v0") }
            try db.execute(sql: v1)
            if legacy {
                try db.execute(sql: "INSERT INTO settings SELECT key,payload FROM settings_v0; DROP TABLE settings_v0")
            }
            try seed(db)
        }
        return result
    }

    // Version zero may already have the original key/value preferences.
    private static let v1 = """
        CREATE TABLE settings(key TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL);
        CREATE TABLE sources(id TEXT PRIMARY KEY NOT NULL, device TEXT, payload TEXT NOT NULL);
        CREATE TABLE devices(id TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL);
        CREATE TABLE heart_rate(
          source TEXT NOT NULL, timestamp INTEGER NOT NULL, external TEXT NOT NULL,
          bpm REAL NOT NULL, quality INTEGER NOT NULL, contact INTEGER NOT NULL, origin TEXT NOT NULL,
          PRIMARY KEY(source,timestamp,external)
        ) WITHOUT ROWID;
        CREATE INDEX hr_time ON heart_rate(timestamp);
        CREATE INDEX hr_external ON heart_rate(external) WHERE external <> '';
        CREATE TABLE heart_rate_minute(
          minute INTEGER NOT NULL, source TEXT NOT NULL, total REAL NOT NULL, n INTEGER NOT NULL,
          low REAL NOT NULL, high REAL NOT NULL, PRIMARY KEY(minute,source)
        ) WITHOUT ROWID;
        CREATE TABLE rr_run(
          id TEXT PRIMARY KEY NOT NULL, source TEXT NOT NULL, start INTEGER NOT NULL, end INTEGER NOT NULL,
          external TEXT, origin TEXT NOT NULL, recording TEXT NOT NULL, sequence INTEGER NOT NULL,
          intervals BLOB NOT NULL CHECK(length(intervals)%4=0), UNIQUE(source,external)
        );
        CREATE INDEX rr_time ON rr_run(end,start);
        CREATE INDEX rr_source ON rr_run(source,end,start);
        CREATE INDEX rr_external ON rr_run(external);
        CREATE TABLE quantity(
          id TEXT PRIMARY KEY NOT NULL, kind TEXT NOT NULL, source TEXT NOT NULL, external TEXT,
          start INTEGER NOT NULL, end INTEGER NOT NULL CHECK(end>=start), value REAL NOT NULL,
          quality INTEGER NOT NULL, payload TEXT NOT NULL, UNIQUE(source,external)
        );
        CREATE INDEX quantity_time ON quantity(kind,start);
        CREATE INDEX quantity_external ON quantity(external);
        CREATE TABLE sleep_segment(
          external TEXT PRIMARY KEY NOT NULL, source TEXT NOT NULL, start INTEGER NOT NULL,
          end INTEGER NOT NULL CHECK(end>start), payload TEXT NOT NULL
        );
        CREATE INDEX segment_time ON sleep_segment(source,start,external);
        CREATE TABLE sleep_session(
          id TEXT PRIMARY KEY NOT NULL, source TEXT NOT NULL, start INTEGER NOT NULL,
          end INTEGER NOT NULL CHECK(end>start), edited INTEGER NOT NULL, generated INTEGER NOT NULL, payload TEXT NOT NULL
        );
        CREATE INDEX sleep_end ON sleep_session(end,start);
        CREATE INDEX sleep_source ON sleep_session(source,generated);
        CREATE TABLE sleep_stage(
          session TEXT NOT NULL REFERENCES sleep_session ON DELETE CASCADE, position INTEGER NOT NULL,
          stage TEXT NOT NULL, start INTEGER NOT NULL, end INTEGER NOT NULL CHECK(end>start), PRIMARY KEY(session,position)
        );
        CREATE TABLE workout(
          id TEXT PRIMARY KEY NOT NULL, source TEXT NOT NULL, start INTEGER NOT NULL,
          end INTEGER NOT NULL CHECK(end>=start), origin TEXT NOT NULL, family TEXT NOT NULL,
          external TEXT UNIQUE, exported TEXT, payload TEXT NOT NULL
        );
        CREATE INDEX workout_time ON workout(end,start);
        CREATE INDEX workout_match ON workout(origin,family,end,start);
        CREATE INDEX workout_export ON workout(exported);
        CREATE TABLE route_point(
          workout TEXT NOT NULL REFERENCES workout ON DELETE CASCADE, timestamp INTEGER NOT NULL,
          payload TEXT NOT NULL, PRIMARY KEY(workout,timestamp)
        );
        CREATE TABLE exercise(id TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL);
        CREATE TABLE exercise_set(
          id TEXT PRIMARY KEY NOT NULL, workout TEXT NOT NULL REFERENCES workout ON DELETE CASCADE,
          exercise TEXT NOT NULL, position INTEGER NOT NULL, ordinal INTEGER NOT NULL, completed INTEGER, payload TEXT NOT NULL
        );
        CREATE INDEX set_workout ON exercise_set(workout,position,ordinal);
        CREATE INDEX set_completed ON exercise_set(completed);
        CREATE INDEX set_history ON exercise_set(exercise,completed);
        CREATE TABLE workout_template(id TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL);
        CREATE TABLE journal_question(id TEXT PRIMARY KEY NOT NULL, payload TEXT NOT NULL);
        CREATE TABLE journal_answer(
          day INTEGER NOT NULL, question TEXT NOT NULL REFERENCES journal_question ON DELETE CASCADE,
          payload TEXT NOT NULL, PRIMARY KEY(day,question)
        );
        CREATE TABLE daily_summary(day INTEGER PRIMARY KEY, payload TEXT NOT NULL);
        CREATE TABLE daily_value(
          day INTEGER NOT NULL REFERENCES daily_summary ON DELETE CASCADE, metric TEXT NOT NULL,
          value REAL NOT NULL, source TEXT, PRIMARY KEY(day,metric)
        );
        CREATE INDEX chart ON daily_value(metric,day,value,source);
        CREATE TABLE dirty_day(day INTEGER PRIMARY KEY, generation INTEGER NOT NULL);
        CREATE TABLE revision(value INTEGER NOT NULL);
        INSERT INTO revision VALUES(0);
        CREATE TABLE sync_checkpoint(key TEXT PRIMARY KEY NOT NULL, data BLOB NOT NULL);
        CREATE TABLE recording_gap(
          id TEXT PRIMARY KEY NOT NULL, source TEXT NOT NULL, start INTEGER NOT NULL,
          end INTEGER NOT NULL CHECK(end>=start), payload TEXT NOT NULL
        );
        CREATE INDEX gap_time ON recording_gap(end,start);
        CREATE TABLE timezone_change(timestamp INTEGER PRIMARY KEY, zone TEXT NOT NULL);
        CREATE TABLE active_session(id INTEGER PRIMARY KEY CHECK(id=1), data BLOB NOT NULL);
        PRAGMA user_version=1;
        """
}
