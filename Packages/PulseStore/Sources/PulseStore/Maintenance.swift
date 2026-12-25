import Foundation
import GRDB
import PulseCore

extension PulseDatabase {
    /// Total bytes on disk including sidecars, or allocated SQLite bytes for an in-memory store.
    public func storageUsage() async throws -> Int64 {
        try await writer.read { [url] db in
            if let url {
                return ["", "-wal", "-shm"].reduce(Int64(0)) { total, suffix in
                    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path + suffix)
                    return total + ((attributes?[.size] as? NSNumber)?.int64Value ?? 0)
                }
            }
            return try Int64.fetchOne(db, sql: "SELECT page_count*page_size FROM pragma_page_count,pragma_page_size") ?? 0
        }
    }

    /// Deletes raw readings that are older than the limits, and stores `keeping` in the same step.
    ///
    /// Nil keeps all raw data. The minute and the run that cross the limit are kept whole.
    ///
    /// Marks no day for recalculation. Nothing new is known about those days, and their scores were calculated
    /// from more than what is left.
    public func applyRetention(
        rawHeartRateDays: Int?, rawRRDays: Int?, keeping: [QuantitySample] = [], now: Date = Date()
    ) async throws {
        func cutoff(_ days: Int) throws -> Int64 {
            guard (0...3_650_000).contains(days) else { throw StoreError.invalidData }
            return ms(now.addingTimeInterval(-Double(days) * 86400))
        }
        let heartRate = try rawHeartRateDays.map { try cutoff($0) / 60000 * 60000 }, intervals = try rawRRDays.map(cutoff)
        try await write([.samples]) { tx in
            try tx.quantities(keeping)
            if let heartRate { try tx.db.execute(sql: "DELETE FROM heart_rate WHERE timestamp<?", arguments: [heartRate]) }
            if let intervals { try tx.db.execute(sql: "DELETE FROM rr_run WHERE end<?", arguments: [intervals]) }
            tx.days = []
        }
    }

    /// Erases all user rows and resets built-in catalogs. A barrier excludes concurrent readers during compaction.
    public func deleteEverything() async throws {
        try await writer.barrierWriteWithoutTransaction { db in
            try db.execute(sql: "PRAGMA secure_delete=ON")
            try db.inTransaction {
                for table in entities {
                    try db.execute(sql: "DELETE FROM \(table)")
                }
                try seed(db)
                return .commit
            }
            // The rows are gone from here on. Compacting is tidying up: failing at it is not a failed deletion.
            try? db.execute(sql: "VACUUM")
            _ = try? Int.fetchOne(db, sql: "PRAGMA wal_checkpoint(TRUNCATE)")
        }
        publish(Set(StoreDomain.allCases))
    }

    func checkDestination(_ target: URL) throws {
        guard target.isFileURL else { throw StoreError.invalidDestination }
        var directory: ObjCBool = false
        if FileManager.default.fileExists(atPath: target.path, isDirectory: &directory), directory.boolValue {
            throw StoreError.invalidDestination
        }
        if let url {
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            let destination = target.standardizedFileURL.resolvingSymlinksInPath().path
            guard !["", "-wal", "-shm", "-journal"].contains(where: { path + $0 == destination }) else {
                throw StoreError.invalidDestination
            }
        }
    }

    /// Publish a closed, standalone SQLite snapshot by atomic rename.
    public func backup(to target: URL) async throws {
        try checkDestination(target)
        try await writer.read { db in
            try atomicFile(target) { temporary in
                let queue = try DatabaseQueue(path: temporary.path)
                try queue.writeWithoutTransaction { dest in
                    try db.backup(to: dest)
                    try dest.execute(sql: "PRAGMA journal_mode=DELETE")
                }
                try queue.close()
            }
        }
    }

    /// Throws unless `restore(from:)` would accept the file. Changes nothing.
    public func checkBackup(_ file: URL) async throws {
        try checkDestination(file)
        try await writer.read { current in try Self.withValidBackup(file, matching: current) { _ in } }
    }

    /// Replaces everything with the backup. Apple Health positions belong to the iPhone that made the backup,
    /// so the next sync reads the whole window again; records that are already here are recognised.
    ///
    /// The backup is copied and prepared first. Replacing the data is then the one last step, and SQLite undoes
    /// that step if it fails.
    public func restore(from file: URL) async throws {
        try checkDestination(file)
        let staging = (url?.deletingLastPathComponent() ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent(UUID().uuidString + Self.stagingSuffix)
        defer { try? FileManager.default.removeItem(at: staging) }
        try await writer.barrierWriteWithoutTransaction { destination in
            let staged = try DatabaseQueue(path: staging.path)
            try Self.withValidBackup(file, matching: destination) { source in
                try staged.writeWithoutTransaction { try source.backup(to: $0) }
            }
            try staged.writeWithoutTransaction { copy in
                try copy.execute(sql: "PRAGMA journal_mode=DELETE")
                try copy.execute(sql: "DELETE FROM sync_checkpoint")
                try copy.backup(to: destination)
            }
            try staged.close()
        }
        publish(Set(StoreDomain.allCases))
    }

    /// Setting that only a demo store has.
    public static let demoMarker = "demo.seededDay"

    static let stagingSuffix = ".staging"

    /// Copies left behind when the app was closed in the middle of a restore.
    static func removeStagedCopies(in directory: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.lastPathComponent.contains(stagingSuffix) { try? FileManager.default.removeItem(at: file) }
    }

    private static func withValidBackup(_ file: URL, matching current: Database, _ body: (Database) throws -> Void) throws {
        var config = Configuration()
        config.readonly = true
        let source = try DatabaseQueue(path: file.path, configuration: config)
        try source.read { db in
            try Schema.validate(db, complete: true)
            func definitions(_ database: Database) throws -> [String] {
                try String.fetchAll(
                    database,
                    sql: "SELECT sql FROM sqlite_master WHERE sql IS NOT NULL AND name NOT LIKE 'sqlite_%' ORDER BY name"
                )
            }
            guard try String.fetchAll(db, sql: "PRAGMA integrity_check") == ["ok"],
                try Row.fetchOne(db, sql: "PRAGMA foreign_key_check") == nil,
                try definitions(db) == definitions(current),
                try Int.fetchOne(db, sql: "SELECT count(*) FROM revision") == 1
            else { throw StoreError.invalidBackup }
            guard try Row.fetchOne(db, sql: "SELECT 1 FROM settings WHERE key=?", arguments: [Self.demoMarker]) == nil else {
                throw StoreError.demoBackup
            }
            try body(db)
        }
    }
}

let entities = [
    "settings", "sources", "devices", "heart_rate", "heart_rate_minute", "rr_run", "quantity",
    "sleep_segment", "sleep_stage", "sleep_session", "route_point", "exercise_set", "workout", "exercise",
    "workout_template", "journal_answer", "journal_question", "daily_value", "daily_summary", "dirty_day",
    "sync_checkpoint", "recording_gap", "timezone_change", "active_session",
]

func atomicFile(_ target: URL, _ body: (URL) throws -> Void) throws {
    let manager = FileManager.default
    let parent = target.deletingLastPathComponent()
    try manager.createDirectory(at: parent, withIntermediateDirectories: true)
    let temporary = parent.appendingPathComponent(UUID().uuidString)
    defer { try? manager.removeItem(at: temporary) }
    try body(temporary)
    if manager.fileExists(atPath: target.path) {
        _ = try manager.replaceItemAt(target, withItemAt: temporary)
    } else {
        try manager.moveItem(at: temporary, to: target)
    }
}
