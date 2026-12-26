import Foundation
import GRDB
import PulseCore

/// Names must be stable and unique across UI and service settings.
public struct SettingKey<Value: Codable & Sendable>: Sendable {
    public let name: String
    public let defaultValue: Value
    public init(_ name: String, defaultValue: Value) {
        self.name = name
        self.defaultValue = defaultValue
    }
}

extension SettingKey where Value == UserProfile {
    public static let profile = Self("profile", defaultValue: UserProfile())
}
extension SettingKey where Value == SourcePriority {
    public static let sourcePriority = Self("sourcePriority", defaultValue: SourcePriority())
}
extension SettingKey where Value == [UUID] {
    /// Workouts recorded here that an Apple Watch took part in. Its copies in Apple Health are never imported, not even after the
    /// record here was deleted.
    static let sharedWorkouts = Self("sharedWorkouts", defaultValue: [])
}

extension PulseDatabase {
    public func noteShared(_ id: UUID) async throws {
        try await write([]) { tx in
            let known = try tx.db.setting(.sharedWorkouts)
            guard !known.contains(id) else { return }
            try tx.db.execute(sql: "INSERT OR REPLACE INTO settings VALUES(?,?)",
                              arguments: [SettingKey.sharedWorkouts.name, try json(known.suffix(4999) + [id])])
        }
    }
}

extension Database {
    func setting<T>(_ key: SettingKey<T>) throws -> T {
        guard let text = try String.fetchOne(self, sql: "SELECT payload FROM settings WHERE key=?", arguments: [key.name])
        else { return key.defaultValue }
        return try decode(text)
    }
}

extension PulseDatabase {
    public func setting<T>(_ key: SettingKey<T>) async throws -> T {
        try await writer.read { try $0.setting(key) }
    }

    public func setSetting<T>(_ key: SettingKey<T>, _ value: T) async throws {
        try await write([.settings]) { tx in
            try tx.db.execute(sql: "INSERT OR REPLACE INTO settings VALUES(?,?)", arguments: [key.name, try json(value)])
            if ["profile", "sourcePriority"].contains(key.name) {
                tx.affectsNights = true
                try tx.invalidateSummaries()
                try tx.markDaysBefore()
            }
        }
    }

    public func timeZoneTimeline() async throws -> TimeZoneTimeline {
        try await writer.read { try $0.timeline() }
    }

    /// Days as scores and screens count them: each begins with its night's sleep.
    public func dayTimeline() async throws -> TimeZoneTimeline {
        try await writer.read { try $0.dayTimeline() }
    }

    /// Recalculates everything once if the start of the days is not known yet: after an update from a version whose days began at
    /// midnight, and after restoring a backup made by one.
    public func adoptDayStarts() async throws {
        guard try await writer.read({ try $0.storedNights() }) == nil else { return }
        try await write([]) { tx in
            guard try tx.db.storedNights() == nil else { return }
            try tx.db.store(nights: try tx.db.nights())
            try tx.invalidateSummaries()
            try tx.markDaysBefore()
        }
    }

    public func recordTimeZone(_ zone: TimeZone, at date: Date) async throws {
        try await write([.settings]) { tx in
            let old = try tx.db.timeline()
            try tx.db.execute(
                sql: "INSERT OR REPLACE INTO timezone_change VALUES(?,?)", arguments: [ms(date), zone.identifier])
            let new = try tx.db.timeline()
            if new != old {
                tx.affectsNights = true
                try tx.invalidateSummaries()
                for table in ["heart_rate_minute", "rr_run", "quantity", "sleep_session", "workout", "recording_gap"] {
                    let fields = table == "heart_rate_minute" ? "minute,minute" : "start,end"
                    try tx.markRows("SELECT \(fields) FROM \(table)")
                }
            }
        }
    }

    public func sources() async throws -> [DataSource] {
        try await writer.read { try $0.records("SELECT payload FROM sources ORDER BY id") }
    }

    public func upsert(source: DataSource) async throws {
        try await write([.devices]) { try $0.source(source) }
    }

    /// Gives sources stored by an older version, or restored from its backup, the brand that is recognised now.
    public func recogniseSources() async throws {
        let changed = try await sources().filter { $0.recognised != $0 }
        guard !changed.isEmpty else { return }
        try await write([.devices]) { tx in
            for source in changed { try tx.source(source.recognised) }
        }
    }

    public func devices() async throws -> [WearableDevice] {
        try await writer.read { try $0.records("SELECT payload FROM devices ORDER BY id") }
    }

    public func upsert(device: WearableDevice) async throws {
        try await write([.devices]) { tx in
            try tx.source(device.source)
            try tx.db.execute(
                sql: "INSERT OR REPLACE INTO devices VALUES(?,?)", arguments: [device.id.uuidString, try json(device)])
        }
    }

    /// Forgetting a device retains its source metadata unless its measurements are also removed.
    public func deleteDevice(id: UUID, deleteData: Bool) async throws {
        try await write([.devices]) { tx in
            try tx.db.execute(sql: "DELETE FROM devices WHERE id=?", arguments: [id.uuidString])
            guard deleteData else { return }
            tx.domains.formUnion([.samples, .sleep, .workouts, .gaps])
            var sources = try Set(
                String.fetchAll(tx.db, sql: "SELECT id FROM sources WHERE device=?", arguments: [id.uuidString]))
            sources.insert(SourceID.bluetooth(id).rawValue)
            for source in sources {
                for table in [
                    "heart_rate", "heart_rate_minute", "rr_run", "quantity", "sleep_segment", "sleep_session", "workout",
                    "recording_gap",
                ] {
                    let fields =
                        table == "heart_rate"
                        ? "timestamp,timestamp" : table == "heart_rate_minute" ? "minute,minute" : "start,end"
                    try tx.markRows("SELECT \(fields) FROM \(table) WHERE source=?", [source])
                    try tx.db.execute(sql: "DELETE FROM \(table) WHERE source=?", arguments: [source])
                }
                // Nights estimated from this heart rate go with it.
                let estimates = "source=? AND json_extract(payload,'$.externalID')=?", arguments: StatementArguments = [SourceID.estimatedSleep.rawValue, source]
                try tx.markRows("SELECT start,end FROM sleep_session WHERE \(estimates)", arguments)
                try tx.db.execute(sql: "DELETE FROM sleep_session WHERE \(estimates)", arguments: arguments)
                try tx.db.execute(sql: "DELETE FROM sources WHERE id=?", arguments: [source])
            }
        }
    }
}

extension Transaction {
    func source(_ source: DataSource) throws {
        let previous: [DataSource] = try db.records("SELECT payload FROM sources WHERE id=?", [source.id.rawValue])
        guard previous.first != source else { return }
        try db.execute(
            sql: "INSERT OR REPLACE INTO sources VALUES(?,?,?)",
            arguments: [source.id.rawValue, source.deviceID?.uuidString, try json(source)])
        if previous.first?.kind != source.kind {
            affectsNights = true
            try invalidateSummaries()
        }
    }

    /// When days begin later, the first hours of a day move to the one before, which may never have been calculated.
    func markDaysBefore() throws {
        let clock = try db.dayTimeline(), known = days
        for day in known where !known.contains(day - 1) {
            let before = clock.interval(for: LocalDay(ordinal: day - 1)), span = [ms(before.start), ms(before.end)]
            let isUsed = try [("heart_rate_minute", "minute"), ("rr_run", "start"), ("workout", "start"), ("sleep_session", "end")].contains {
                try Row.fetchOne(db, sql: "SELECT 1 FROM \($0.0) WHERE \($0.1)>=? AND \($0.1)<? LIMIT 1", arguments: StatementArguments(span)) != nil
            } || db.hasQuantities(in: before)
            if isUsed { days.insert(day - 1) }
        }
    }

    func invalidateSummaries() throws {
        days.formUnion(try Int.fetchAll(db, sql: "SELECT day FROM daily_summary UNION SELECT day FROM dirty_day"))
    }
}
