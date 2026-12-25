import Foundation
import GRDB
import PulseCore

public struct DirtyDay: Sendable, Hashable {
    public let day: LocalDay
    public let generation: Int64
    /// The day's own measurements are unchanged. It only has to follow an earlier day.
    public var isDependent: Bool { generation == 0 }

    public init(day: LocalDay, generation: Int64) {
        self.day = day
        self.generation = generation
    }
}

extension PulseDatabase {
    public func dirtyDays() async throws -> [DirtyDay] {
        try await writer.read { db in
            try Row.fetchAll(db, sql: "SELECT * FROM dirty_day ORDER BY day").map {
                DirtyDay(day: LocalDay(ordinal: $0[0]), generation: $0[1])
            }
        }
    }

    /// Remembers days that have to follow a change on an earlier day, so that an interrupted recalculation is
    /// completed later. Days with changes of their own keep their generation.
    public func markDependent(_ days: [LocalDay]) async throws {
        try await write([]) { tx in
            let statement = try tx.db.cachedStatement(sql: "INSERT OR IGNORE INTO dirty_day VALUES(?,0)")
            for day in days { try statement.execute(arguments: [day.ordinal]) }
        }
    }

    /// Invalidate the boundary and all cached or pending days from it forward.
    public func markDirty(from day: LocalDay) async throws {
        try await write([.summaries]) { tx in
            try tx.invalidateSummaries()
            tx.days = tx.days.filter { $0 >= day.ordinal }
            tx.days.insert(day.ordinal)
        }
    }

    public func summaries(in range: DayRange) async throws -> [DailySummary] {
        try await writer.read {
            try $0.records(
                "SELECT payload FROM daily_summary WHERE day BETWEEN ? AND ? ORDER BY day",
                [range.first.ordinal, range.last.ordinal])
        }
    }

    public func lastSummary(before day: LocalDay) async throws -> DailySummary? {
        try await writer.read {
            try $0.records("SELECT payload FROM daily_summary WHERE day<? ORDER BY day DESC LIMIT 1", [day.ordinal]).first
        }
    }

    public func summary(for day: LocalDay) async throws -> DailySummary? {
        try await summaries(in: DayRange(day, day)).first
    }

    /// Nil generation means a clean look-ahead day. Reject stale results without replacing newer cache entries.
    @discardableResult
    public func commit(summary: DailySummary, generation: Int64?) async throws -> Bool {
        try await write([.summaries]) { tx in
            let day = summary.day.ordinal
            guard
                try Int64.fetchOne(tx.db, sql: "SELECT generation FROM dirty_day WHERE day=?", arguments: [day])
                    == generation
            else {
                tx.domains.removeAll()
                return false
            }
            try tx.db.execute(sql: "INSERT OR REPLACE INTO daily_summary VALUES(?,?)", arguments: [day, try json(summary)])
            for (metric, value) in summary.values {
                try tx.db.execute(
                    sql: "INSERT INTO daily_value VALUES(?,?,?,?)",
                    arguments: [day, metric.rawValue, value, summary.valueSources[metric]?.rawValue])
            }
            try tx.db.execute(sql: "DELETE FROM dirty_day WHERE day=?", arguments: [day])
            return true
        }
    }
}

extension PulseDatabase {
    /// Reads only the covering metric index. Missing days are absent.
    public func dailyValues(metrics: Set<MetricID>, in range: DayRange) async throws -> [MetricID: [LocalDay: Double]] {
        try await writer.read { db in
            var result: [MetricID: [LocalDay: Double]] = [:]
            for metric in metrics {
                let rows = try Row.fetchCursor(
                    db, sql: "SELECT day,value FROM daily_value WHERE metric=? AND day BETWEEN ? AND ?",
                    arguments: [metric.rawValue, range.first.ordinal, range.last.ordinal])
                while let row = try rows.next() { result[metric, default: [:]][LocalDay(ordinal: row[0])] = row[1] }
            }
            return result
        }
    }

    public func firstRecordedDay() async throws -> LocalDay? {
        try await writer.read { db in
            let first = try Int64.fetchOne(
                db,
                sql: """
                    SELECT min(t) FROM (
                      SELECT min(timestamp) t FROM heart_rate UNION ALL SELECT min(minute) FROM heart_rate_minute
                      UNION ALL SELECT min(start) FROM rr_run UNION ALL SELECT min(start) FROM quantity
                      UNION ALL SELECT min(start) FROM sleep_session UNION ALL SELECT min(start) FROM workout
                    )
                    """)
            let day = try Int.fetchOne(
                db, sql: "SELECT min(day) FROM (SELECT day FROM journal_answer UNION ALL SELECT day FROM daily_summary)")
            let timeline = try db.dayTimeline()
            return [first.map { timeline.day(for: instant($0)) }, day.map { LocalDay(ordinal: $0) }].compactMap { $0 }.min()
        }
    }
}
