import Foundation
import GRDB
import PulseCore

public struct InsertOutcome: Sendable, Equatable {
    public let inserted: Int
    public let duplicates: Int
}

extension PulseDatabase {
    /// Duplicate source, instant and external ID triples are ignored.
    @discardableResult
    public func insert(heartRate: [HeartRateSample]) async throws -> InsertOutcome {
        try await write([.samples]) { try $0.insert(heartRate) }
    }

    public func latestHeartRate() async throws -> HeartRateSample? {
        try await writer.read { db in
            guard let row = try Row.fetchOne(db, sql: "SELECT * FROM heart_rate ORDER BY timestamp DESC LIMIT 1") else {
                return nil
            }
            guard let quality = SampleQuality(rawValue: row["quality"]),
                let contact = SensorContact(rawValue: row["contact"]),
                let origin = CaptureOrigin(rawValue: row["origin"])
            else { throw StoreError.invalidData }
            let external: String = row["external"]
            return HeartRateSample(
                timestamp: instant(row["timestamp"]), bpm: row["bpm"], sourceID: SourceID(row["source"]),
                quality: quality, contact: contact, origin: origin, externalID: external.isEmpty ? nil : external)
        }
    }

    /// Unresolved minutes in time/source order. Nil includes every source.
    public func heartRateMinutes(in interval: DateInterval, sources: Set<SourceID>? = nil) async throws -> [HeartRateBucket]
    {
        try await writer.read { db in
            try Row.fetchAll(db, sql: minuteSQL, arguments: [ms(interval.start), ms(interval.end)]).compactMap { row in
                let source = SourceID(row["source"])
                guard sources?.contains(source) != false else { return nil }
                let total: Double = row["total"]
                let n: Int = row["n"]
                return HeartRateBucket(
                    start: instant(row["minute"]), duration: 60, average: total / Double(n),
                    minimum: row["low"], maximum: row["high"], count: n, sourceID: source)
            }
        }
    }

    /// Single-source mode picks the most covered enabled source, breaking ties by priority.
    public func heartRateMinutes(in interval: DateInterval, priority: SourcePriority, singleSource: Bool = false)
        async throws -> [HeartRateBucket]
    {
        try await writer.read { db in
            try db.buckets(interval, 60, priority, singleSource)
        }
    }

    /// Bucket width is a whole number of minutes in seconds, aligned to the interval.
    /// A bucket spanning several winning sources is labelled derived.
    public func heartRateBuckets(in interval: DateInterval, bucket: TimeInterval, priority: SourcePriority) async throws
        -> [HeartRateBucket]
    {
        guard bucket >= 60, bucket < Double(Int64.max / 1000), bucket.truncatingRemainder(dividingBy: 60) == 0 else {
            throw StoreError.invalidData
        }
        return try await writer.read { try $0.buckets(interval, bucket, priority, false) }
    }

    public func deleteSamples(externalIDs: [String]) async throws {
        try await write([.samples]) { try $0.deleteSamples(externalIDs) }
    }
}

let minuteSQL = "SELECT * FROM heart_rate_minute WHERE minute>=? AND minute<? ORDER BY minute,source"
private func minute(_ timestamp: Int64) -> Int64 { timestamp - ((timestamp % 60000 + 60000) % 60000) }

private struct Aggregate {
    var total: Double
    var count: Int
    var low: Double
    var high: Double

    mutating func add(_ other: Aggregate) {
        total += other.total
        count += other.count
        low = min(low, other.low)
        high = max(high, other.high)
    }
}

extension Transaction {
    func insert(_ samples: [HeartRateSample]) throws -> InsertOutcome {
        let statement = try db.cachedStatement(sql: "INSERT INTO heart_rate VALUES(?,?,?,?,?,?,?) ON CONFLICT DO NOTHING")
        let rollup = try db.cachedStatement(
            sql: """
                INSERT INTO heart_rate_minute VALUES(?,?,?,?,?,?)
                ON CONFLICT(minute,source) DO UPDATE SET total=total+excluded.total,n=n+excluded.n,
                  low=min(low,excluded.low),high=max(high,excluded.high)
                """)
        var inserted = 0
        var pending: (Int64, String, Aggregate)?
        func drain() throws {
            if let (time, source, a) = pending {
                try rollup.execute(arguments: [time, source, a.total, a.count, a.low, a.high])
            }
        }
        for sample in samples {
            let time = ms(sample.timestamp)
            let source = sample.sourceID.rawValue
            let bpm = sample.bpm
            guard bpm.isFinite else { throw StoreError.invalidData }
            try statement.execute(arguments: [
                source, time, sample.externalID ?? "", bpm, sample.quality.rawValue,
                sample.contact.rawValue, sample.origin.rawValue,
            ])
            guard db.changesCount > 0 else { continue }
            inserted += 1
            try mark(instant(time))
            guard sample.quality != .suspect else { continue }
            let value = Aggregate(total: bpm, count: 1, low: bpm, high: bpm)
            if pending?.0 == minute(time), pending?.1 == source {
                pending?.2.add(value)
            } else {
                try drain()
                pending = (minute(time), source, value)
            }
        }
        try drain()
        return InsertOutcome(inserted: inserted, duplicates: samples.count - inserted)
    }

    func deleteSamples(_ ids: [String]) throws {
        var affected: [String: Set<Int64>] = [:]
        for id in Set(ids) where !id.isEmpty {
            for row in try Row.fetchAll(
                db, sql: "SELECT source,timestamp FROM heart_rate WHERE external=? AND external<>''", arguments: [id])
            {
                let time: Int64 = row[1]
                try mark(instant(time))
                affected[row[0], default: []].insert(minute(time))
            }
            try db.execute(sql: "DELETE FROM heart_rate WHERE external=? AND external<>''", arguments: [id])
            for table in ["quantity", "rr_run"] {
                try markRows("SELECT start,end FROM \(table) WHERE external=?", [id])
                try db.execute(sql: "DELETE FROM \(table) WHERE external=?", arguments: [id])
            }
        }
        for (source, minutes) in affected {
            for time in minutes {
                try db.execute(sql: "DELETE FROM heart_rate_minute WHERE minute=? AND source=?", arguments: [time, source])
                try db.execute(
                    sql: """
                        INSERT INTO heart_rate_minute SELECT ?,source,sum(bpm),count(*),min(bpm),max(bpm)
                        FROM heart_rate WHERE source=? AND timestamp>=? AND timestamp<? AND quality<>2 GROUP BY source
                        """, arguments: [time, source, time, time + 60000])
            }
        }
    }
}

extension Database {
    func ranks(_ priority: SourcePriority, _ kind: QuantityKind, _ ids: [String]) throws -> [String: Int] {
        try ranks(ids) { priority.ranked($0, for: kind) }
    }

    func sleepRanks(_ priority: SourcePriority, _ ids: [String]) throws -> [String: Int] {
        try ranks(ids) { priority.ranked($0, for: nil) }
    }

    private func ranks(_ ids: [String], _ order: ([DataSource]) -> [DataSource]) throws -> [String: Int] {
        let sources: [DataSource] = try records("SELECT payload FROM sources")
        let known = Dictionary(uniqueKeysWithValues: sources.map { ($0.id.rawValue, $0) })
        let candidates = Set(ids).map { id in
            known[id]
                ?? DataSource(
                    id: SourceID(id),
                    kind: id == "manual" ? .manual : id.hasPrefix("ble.") ? .bluetoothHeartRate : .healthKit, name: id)
        }
        return Dictionary(
            uniqueKeysWithValues: order(candidates).enumerated().map { ($1.id.rawValue, $0) })
    }

    fileprivate func buckets(_ interval: DateInterval, _ seconds: Double, _ priority: SourcePriority, _ single: Bool) throws
        -> [HeartRateBucket]
    {
        let start = ms(interval.start)
        let width = Int64(seconds * 1000)
        let args: StatementArguments = [start, ms(interval.end)]
        let coverage = try Row.fetchAll(
            self,
            sql: """
                SELECT source,count(*) AS n FROM heart_rate_minute WHERE minute>=? AND minute<? GROUP BY source
                """, arguments: args)
        let ranks = try ranks(priority, .heartRate, coverage.map { $0["source"] })
        let best = coverage.compactMap { row -> (Int, Int)? in
            let count: Int = row["n"]
            return ranks[row["source"]].map { (-count, $0) }
        }.min(by: <)?.1
        // Common year-chart path. Reduce a single eligible source entirely inside SQLite.
        if width > 60000, ranks.count == 1, let source = ranks.keys.first {
            return try Row.fetchAll(
                self,
                sql: """
                    SELECT (minute-?)/? AS slot,sum(total)/sum(n),min(low),max(high),sum(n)
                    FROM heart_rate_minute WHERE minute>=? AND minute<? AND source=?
                    GROUP BY slot ORDER BY slot
                    """, arguments: [start, width, start, ms(interval.end), source]
            ).map { row in
                let slot: Int64 = row[0]
                return HeartRateBucket(
                    start: instant(start + slot * width), duration: seconds, average: row[1],
                    minimum: row[2], maximum: row[3], count: row[4], sourceID: SourceID(source))
            }
        }
        var output: [HeartRateBucket] = []
        var current: (Int64, String, Aggregate)?
        func emit() {
            guard let (time, source, a) = current else { return }
            output.append(
                .init(
                    start: instant(time), duration: seconds, average: a.total / Double(a.count),
                    minimum: a.low, maximum: a.high, count: a.count, sourceID: SourceID(source)))
        }
        var winner: (time: Int64, rank: Int, source: String, value: Aggregate)?
        func consume() {
            guard let winner else { return }
            let time = width == 60000 ? winner.time : start + (winner.time - start) / width * width
            if current?.0 != time {
                emit()
                current = (time, winner.source, winner.value)
            } else {
                if current?.1 != winner.source { current?.1 = SourceID.derived.rawValue }
                current?.2.add(winner.value)
            }
        }
        let cursor = try Row.fetchCursor(self, sql: minuteSQL, arguments: args)
        while let row = try cursor.next() {
            let source: String = row[1]
            guard let rank = ranks[source], !single || rank == best else { continue }
            let time: Int64 = row[0]
            if winner?.time != time { consume() } else if let winner, winner.rank <= rank { continue }
            winner = (time, rank, source, Aggregate(total: row[2], count: row[3], low: row[4], high: row[5]))
        }
        consume()
        emit()
        return output
    }
}
