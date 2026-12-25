import Foundation
import GRDB
import PulseCore

/// One anchored page. Deletions are applied first and the checkpoint is written last.
public struct ImportBatch: Sendable {
    public var key: String
    public var anchor: Data
    public var sources: [DataSource]
    public var heartRate: [HeartRateSample]
    public var rr: [RRRun]
    public var quantities: [QuantitySample]
    public var segments: [SleepSegment]
    public var workouts: [Workout]
    public var deletedExternalIDs: [String]
    /// Workouts are read again to learn more about them. One that is not stored, because it was deleted here, stays away.
    public var updatesWorkoutsOnly = false

    public init(
        key: String, anchor: Data, sources: [DataSource] = [], heartRate: [HeartRateSample] = [],
        rr: [RRRun] = [], quantities: [QuantitySample] = [], segments: [SleepSegment] = [],
        workouts: [Workout] = [], deletedExternalIDs: [String] = []
    ) {
        self.key = key
        self.anchor = anchor
        self.sources = sources
        self.heartRate = heartRate
        self.rr = rr
        self.quantities = quantities
        self.segments = segments
        self.workouts = workouts
        self.deletedExternalIDs = deletedExternalIDs
    }
}

extension PulseDatabase {
    public func checkpoint(_ key: String) async throws -> Data? {
        try await writer.read {
            try Data.fetchOne($0, sql: "SELECT data FROM sync_checkpoint WHERE key=?", arguments: [key])
        }
    }

    public func setCheckpoint(_ key: String, data: Data?) async throws {
        try await write([.settings]) { tx in
            try tx.db.execute(sql: "DELETE FROM sync_checkpoint WHERE key=?", arguments: [key])
            if let data { try tx.db.execute(sql: "INSERT INTO sync_checkpoint VALUES(?,?)", arguments: [key, data]) }
        }
    }

    public func commitImport(_ batch: ImportBatch) async throws {
        try await write([.settings]) { tx in
            let deleted = batch.deletedExternalIDs
            if !batch.sources.isEmpty { tx.domains.insert(.devices) }
            for source in batch.sources { try tx.source(source) }
            if !deleted.isEmpty || !batch.heartRate.isEmpty || !batch.rr.isEmpty || !batch.quantities.isEmpty {
                tx.domains.insert(.samples)
                try tx.deleteSamples(deleted)
                _ = try tx.insert(batch.heartRate)
                try tx.insertRR(batch.rr)
                try tx.quantities(batch.quantities)
            }
            if !deleted.isEmpty || !batch.segments.isEmpty {
                tx.domains.insert(.sleep)
                try tx.importSleep(batch.segments, deleted)
            }
            if !deleted.isEmpty || !batch.workouts.isEmpty {
                tx.domains.insert(.workouts)
                for id in deleted {
                    try tx.markWorkoutAndMatches("external=? AND origin='imported'", id)
                    try tx.db.execute(sql: "DELETE FROM workout WHERE external=? AND origin='imported'", arguments: [id])
                }
                for workout in batch.workouts {
                    if batch.updatesWorkoutsOnly, try !tx.exists(workout.id) { continue }
                    try tx.saveImported(workout)
                }
            }
            try tx.db.execute(
                sql: "INSERT OR REPLACE INTO sync_checkpoint VALUES(?,?)", arguments: [batch.key, batch.anchor])
        }
    }
}
