import Foundation
import GRDB
import PulseCore

extension PulseDatabase {
    public func insert(rr: [RRRun]) async throws {
        try await write([.samples]) { try $0.insertRR(rr) }
    }

    public func insert(rr: RRRun) async throws { try await insert(rr: [rr]) }

    /// Returns entire runs overlapping the half-open interval, without joining chunks.
    public func rrRuns(in interval: DateInterval, source: SourceID? = nil) async throws -> [RRRun] {
        try await writer.read { db in
            var args: StatementArguments = [ms(interval.start), ms(interval.end)]
            var sql = "SELECT * FROM rr_run WHERE end>? AND start<?"
            if let source {
                sql += " AND source=?"
                args += [source.rawValue]
            }
            return try Row.fetchAll(db, sql: sql + " ORDER BY start,sequence", arguments: args).map { row in
                guard let id = UUID(uuidString: row["id"]), let recording = UUID(uuidString: row["recording"]),
                    let origin = CaptureOrigin(rawValue: row["origin"])
                else { throw StoreError.invalidData }
                let data: Data = row["intervals"]
                let values = data.withUnsafeBytes { buffer in
                    stride(from: 0, to: buffer.count, by: 4).map {
                        Float(bitPattern: UInt32(littleEndian: buffer.loadUnaligned(fromByteOffset: $0, as: UInt32.self)))
                    }
                }
                return RRRun(
                    id: id, start: instant(row["start"]), milliseconds: values, sourceID: SourceID(row["source"]),
                    origin: origin, recordingID: recording, sequence: row["sequence"], externalID: row["external"])
            }
        }
    }

    public func rrSources(in interval: DateInterval) async throws -> [SourceID] {
        try await writer.read { db in
            try String.fetchAll(
                db, sql: "SELECT DISTINCT source FROM rr_run WHERE end>? AND start<? ORDER BY source",
                arguments: [ms(interval.start), ms(interval.end)]
            ).map { SourceID($0) }
        }
    }

    public func upsert(quantities: [QuantitySample]) async throws {
        try await write([.samples]) { try $0.quantities(quantities) }
    }

    /// Replaces by sample start, including empty hours. Mismatched rows roll back the replacement.
    public func replaceQuantities(
        kind: QuantityKind, source: SourceID, in interval: DateInterval, with samples: [QuantitySample]
    ) async throws {
        try await write([.samples]) { tx in
            guard
                samples.allSatisfy({
                    $0.kind == kind && $0.sourceID == source && $0.start >= interval.start && $0.start < interval.end
                })
            else { throw StoreError.invalidData }
            let filter = "kind=? AND source=? AND start>=? AND start<?"
            let args: StatementArguments = [kind.rawValue, source.rawValue, ms(interval.start), ms(interval.end)]
            try tx.markRows("SELECT start,end FROM quantity WHERE " + filter, args)
            try tx.db.execute(sql: "DELETE FROM quantity WHERE " + filter, arguments: args)
            try tx.quantities(samples)
        }
    }

    public func quantities(kind: QuantityKind, in interval: DateInterval) async throws -> [QuantitySample] {
        try await writer.read { db in
            try db.records(
                "SELECT payload FROM quantity WHERE \(belongs(kind)) ORDER BY start,id", span(kind, interval))
        }
    }

    /// Selects one enabled source for the day and sums cumulative quantities or averages readings.
    public func resolvedDaily(
        kind: QuantityKind, in interval: DateInterval, priority: SourcePriority,
        context: MeasurementContext? = nil
    ) async throws -> DayInputs.ResolvedQuantity? {
        try await writer.read { db in
            let values = try db.daily(kind, interval, context)
            let ranks = try db.ranks(priority, kind, values.map { $0.sourceID.rawValue })
            return values.first { ranks[$0.sourceID.rawValue] == 0 }
        }
    }

    /// Per-source aggregates exclude morning readings and suspect samples.
    public func resolvedDailyBySource(kind: QuantityKind, in interval: DateInterval) async throws -> [SourceID: Double] {
        try await writer.read { db in
            Dictionary(uniqueKeysWithValues: try db.daily(kind, interval, nil).map { ($0.sourceID, $0.value) })
        }
    }

    public func lastSampleDates() async throws -> [SourceID: Date] {
        try await writer.read { db in
            let rows = try Row.fetchAll(
                db,
                sql: """
                    SELECT source,max(t) FROM (
                        SELECT source,max(timestamp) t FROM heart_rate GROUP BY source
                        UNION ALL SELECT source,max(minute) FROM heart_rate_minute GROUP BY source
                        UNION ALL SELECT source,max(end) FROM quantity GROUP BY source
                        UNION ALL SELECT source,max(end) FROM rr_run GROUP BY source
                        UNION ALL SELECT source,max(end) FROM sleep_session GROUP BY source
                        UNION ALL SELECT source,max(end) FROM workout GROUP BY source
                    ) GROUP BY source
                    """)
            return Dictionary(uniqueKeysWithValues: rows.map { (SourceID($0[0]), instant($0[1])) })
        }
    }

    public func insert(gap: RecordingGap) async throws {
        try await write([.gaps]) { tx in
            try tx.markRows("SELECT start,end FROM recording_gap WHERE id=?", [gap.id.uuidString])
            try tx.mark(gap.start, gap.end)
            try tx.db.execute(
                sql: "INSERT OR REPLACE INTO recording_gap VALUES(?,?,?,?,?)",
                arguments: [gap.id.uuidString, gap.sourceID.rawValue, ms(gap.start), ms(gap.end), try json(gap)])
        }
    }

    public func gaps(in interval: DateInterval) async throws -> [RecordingGap] {
        try await writer.read {
            try $0.records(
                "SELECT payload FROM recording_gap WHERE end>? AND start<? ORDER BY start",
                [ms(interval.start), ms(interval.end)])
        }
    }
}

extension Transaction {
    func insertRR(_ runs: [RRRun]) throws {
        for run in runs {
            guard !run.milliseconds.isEmpty, run.milliseconds.allSatisfy({ $0.isFinite }) else {
                throw StoreError.invalidData
            }
            let bytes = run.milliseconds.map { $0.bitPattern.littleEndian }.withUnsafeBytes { Data($0) }
            try db.execute(
                sql: "INSERT INTO rr_run VALUES(?,?,?,?,?,?,?,?,?) ON CONFLICT DO NOTHING",
                arguments: [
                    run.id.uuidString, run.sourceID.rawValue, ms(run.start), ms(run.end), run.externalID,
                    run.origin.rawValue, run.recordingID.uuidString, run.sequence, bytes,
                ])
            if db.changesCount > 0 { try mark(run.start, run.end) }
        }
    }

    func quantities(_ samples: [QuantitySample]) throws {
        for sample in samples {
            let id = sample.id.uuidString
            let source = sample.sourceID.rawValue
            try markRows(
                "SELECT start,end FROM quantity WHERE id=? OR (source=? AND external=?)", [id, source, sample.externalID])
            try mark(sample.start, sample.end)
            try db.execute(
                sql: "INSERT OR REPLACE INTO quantity VALUES(?,?,?,?,?,?,?,?,?)",
                arguments: [
                    id, sample.kind.rawValue, source, sample.externalID, ms(sample.start), ms(sample.end),
                    sample.value, sample.quality.rawValue, try json(sample),
                ])
        }
    }
}

/// `QuantitySample.position` of a reading that is not a total. The longest span also bounds the search below.
private let quantityPosition = "CASE WHEN end-start>\(longestReading) THEN start ELSE (start+end)/2 END"
private let longestReading = Int64(QuantitySample.longestSpan * 1000)

/// A total belongs to the day its hour starts in. Any other reading belongs where its middle is: Apple's resting heart rate covers a
/// calendar day from midnight on, also when that person went to bed at two.
private func belongs(_ kind: QuantityKind) -> String {
    kind.isCumulative ? "kind=? AND start>=? AND start<?" : "kind=? AND start>=? AND start<? AND \(quantityPosition)>=? AND \(quantityPosition)<?"
}

private func span(_ kind: QuantityKind, _ interval: DateInterval) -> StatementArguments {
    let start = ms(interval.start), end = ms(interval.end)
    // The first condition only lets the index narrow the search.
    return kind.isCumulative ? [kind.rawValue, start, end] : [kind.rawValue, start - longestReading / 2, end, start, end]
}

extension Database {
    func hasQuantities(in interval: DateInterval) throws -> Bool {
        try QuantityKind.allCases.contains { try Row.fetchOne(self, sql: "SELECT 1 FROM quantity WHERE \(belongs($0)) LIMIT 1", arguments: span($0, interval)) != nil }
    }

    fileprivate func daily(_ kind: QuantityKind, _ interval: DateInterval, _ context: MeasurementContext?) throws
        -> [DayInputs.ResolvedQuantity]
    {
        let rows = try Row.fetchAll(
            self,
            sql: """
                SELECT source,sum(value),avg(value),count(*) FROM quantity
                WHERE \(belongs(kind)) AND quality<>2
                  AND (kind NOT IN ('hrvRMSSD','hrvSDNN') OR value>0)
                  AND CASE WHEN ? IS NULL THEN json_extract(payload,'$.context')!='morning'
                           ELSE json_extract(payload,'$.context')=? END
                GROUP BY source
                """, arguments: span(kind, interval) + [context?.rawValue, context?.rawValue])
        return rows.map { .init(value: $0[kind.isCumulative ? 1 : 2], sourceID: SourceID($0[0]), sampleCount: $0[3]) }
    }
}
