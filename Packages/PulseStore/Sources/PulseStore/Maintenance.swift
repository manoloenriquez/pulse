import CryptoKit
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

    /// Deletes raw readings older than `days` without losing what was learned from them.
    ///
    /// Heart rate survives as minute averages. Nightly HRV would not survive, because it can only be calculated
    /// from heartbeat intervals, so the result of each night that loses some is first saved as a value of its own.
    /// All of it is one step, so a deletion or an import at the same moment comes before it or after it, never between.
    ///
    /// Marks no day for recalculation. Nothing new is known about those days, and their scores were calculated
    /// from more than what is left. While one of them still waits for its calculation, nothing is deleted.
    /// - Returns: Whether the readings were deleted.
    @discardableResult
    public func trimRawData(olderThan days: Int, now: Date) async throws -> Bool {
        guard (0...3_650_000).contains(days) else { throw StoreError.invalidData }
        let limit = ms(now.addingTimeInterval(-Double(days) * 86400))
        return try await write([.samples]) { tx in
            let timeline = try tx.db.dayTimeline()
            // One day more: a night that began before the limit belongs to the morning after it.
            let last = timeline.day(for: instant(limit)) + 1
            guard try Row.fetchOne(tx.db, sql: "SELECT 1 FROM dirty_day WHERE day<=?", arguments: [last.ordinal]) == nil else {
                tx.domains = []
                return false
            }
            if let first = try Int64.fetchOne(tx.db, sql: "SELECT min(end) FROM rr_run WHERE end<?", arguments: [limit]) {
                let nights: [DailySummary] = try tx.db.records(
                    "SELECT payload FROM daily_summary WHERE day BETWEEN ? AND ?",
                    [timeline.day(for: instant(first)).ordinal, last.ordinal])
                for night in nights { try tx.keepHRV(of: night, losing: limit, timeline) }
            }
            // The minute and the run that cross the limit are kept whole.
            try tx.db.execute(sql: "DELETE FROM heart_rate WHERE timestamp<?", arguments: [limit / 60000 * 60000])
            try tx.db.execute(sql: "DELETE FROM rr_run WHERE end<?", arguments: [limit])
            tx.days = []
            return true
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
            // Everything is in place by now, and the copy is deleted anyway.
            try? staged.close()
        }
        publish(Set(StoreDomain.allCases))
    }

    /// Setting that only a demo store has.
    public static let demoMarker = "demo.seededDay"

    static let stagingSuffix = ".staging"

    /// Copies left behind when the app was closed in the middle of a restore.
    static func removeStagedCopies(in directory: URL) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isRegularFileKey])) ?? []
        for file in files where isStagedCopy(file.lastPathComponent) {
            guard (try? file.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true else { continue }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Only names made here: an identifier, the suffix, and what SQLite may add. Any other file is not ours to delete.
    private static func isStagedCopy(_ name: String) -> Bool {
        let base = ["-wal", "-shm", "-journal"].first(where: name.hasSuffix).map { String(name.dropLast($0.count)) } ?? name
        return base.hasSuffix(stagingSuffix) && UUID(uuidString: String(base.dropLast(stagingSuffix.count))) != nil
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

extension Transaction {
    /// Saves the nightly HRV of every source whose intervals from that night are about to go.
    fileprivate func keepHRV(of summary: DailySummary, losing limit: Int64, _ timeline: TimeZoneTimeline) throws {
        let day = timeline.interval(for: summary.day), sleep = summary.sleep.value
        let night = sleep.map { DateInterval(start: $0.bedtime, end: max($0.bedtime, $0.wakeTime)) }
            ?? DateInterval(start: day.start.addingTimeInterval(-12 * 3600), end: day.end)
        let moment = sleep?.wakeTime ?? day.start.addingTimeInterval(day.duration / 4)
        for (metric, kind) in [(MetricID.hrvRMSSD, QuantityKind.hrvRMSSD), (.hrvSDNN, .hrvSDNN)] {
            for (source, value) in summary.sourceValues[metric] ?? [:] {
                let losesIntervals = try Row.fetchOne(
                    db, sql: "SELECT 1 FROM rr_run WHERE source=? AND end>? AND end<? AND start<? LIMIT 1",
                    arguments: [source.rawValue, ms(night.start), limit, ms(night.end)]) != nil
                guard losesIntervals else { continue }
                // The same night always gives the same ID, so running twice replaces instead of duplicating.
                let digest = Array(SHA256.hash(data: Data("\(kind.rawValue)|\(source)|\(summary.day)".utf8)).prefix(16))
                let id = digest.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
                try quantities([
                    QuantitySample(
                        id: id, kind: kind, start: moment, value: value, sourceID: source, origin: .derived, context: .overnight)
                ])
            }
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
