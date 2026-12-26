import CryptoKit
import Foundation
import GRDB
import PulseCore

extension PulseDatabase {
    public func importSleep(segments: [SleepSegment], deleting: [String] = []) async throws {
        try await write([.sleep]) { try $0.importSleep(segments, deleting) }
    }

    public func upsert(sleep: SleepSession) async throws {
        try await write([.sleep]) { try $0.saveSleep(sleep, generated: false) }
    }

    public func deleteSleep(id: UUID) async throws {
        try await write([.sleep]) { tx in
            let session: SleepSession? = try tx.db.records("SELECT payload FROM sleep_session WHERE id=?", [id.uuidString]).first
            if let session, session.isEstimated {
                // Otherwise the next calculation would bring it back.
                let day = try tx.db.timeline().calendarDay(for: session.end), key = SettingKey.dismissedEstimates
                let days = Set(try tx.db.setting(key)).union([day.ordinal]).sorted()
                try tx.db.execute(sql: "INSERT OR REPLACE INTO settings VALUES(?,?)", arguments: [key.name, try json(days)])
            }
            try tx.markSleep(id.uuidString)
            try tx.db.execute(sql: "DELETE FROM sleep_session WHERE id=?", arguments: [id.uuidString])
        }
    }

    /// All visible sessions overlapping the interval, before source selection.
    public func sleepSessions(in interval: DateInterval) async throws -> [SleepSession] {
        try await writer.read { try $0.sleep(interval, ending: false) }
    }

    public func sleepSessions(endingIn interval: DateInterval) async throws -> [SleepSession] {
        try await writer.read { try $0.sleep(interval, ending: true) }
    }

    /// Resolve complete overlap clusters before filtering by wake day.
    public func sleepSessions(endingIn interval: DateInterval, priority: SourcePriority) async throws -> [SleepSession] {
        try await writer.read { db in
            try db.resolvedSleep(interval, priority).filter { $0.end >= interval.start && $0.end < interval.end }
        }
    }

    /// Grows with every change to the measurements. Lets a result be refused if they changed since they were read.
    public func revision() async throws -> Int64 {
        try await writer.read { try Int64.fetchOne($0, sql: "SELECT value FROM revision") ?? 0 }
    }

    /// Stores the estimate of one night, or keeps the one that is there if it is practically the same. Nothing here deletes one:
    /// readings that end after waking say nothing against it, and sleep that was recorded or entered hides it, see `resolvedSleep`.
    /// - Returns: `false` if the measurements changed since `revision`. Then it has to be worked out again.
    public func save(estimate: SleepSession, for day: LocalDay, revision: Int64) async throws -> Bool {
        try await write([.sleep]) { tx in
            let id = estimateID(day), db = tx.db
            tx.domains = []
            guard try Int64.fetchOne(db, sql: "SELECT value FROM revision") == revision else { return false }
            let priority = try db.setting(.sourcePriority)
            guard priority.allows(estimate), try !db.setting(.dismissedEstimates).contains(day.ordinal),
                  try !db.hasNight(insteadOf: estimate, priority, db.timeline()) else { return true }
            let session = SleepSession(id: id, start: estimate.start, end: estimate.end, origin: .imported, sourceID: .estimatedSleep,
                                       timeZoneIdentifier: estimate.timeZoneIdentifier, stages: estimate.stages, externalID: estimate.externalID)
            // Every new reading moves the times a little. Not worth calculating two days again for.
            let stored: SleepSession? = try db.records("SELECT payload FROM sleep_session WHERE id=?", [id.uuidString]).first
            if let stored, stored.externalID == session.externalID, abs(stored.start.timeIntervalSince(session.start)) < 300,
               abs(stored.end.timeIntervalSince(session.end)) < 300,
               abs((stored.asleepDuration ?? 0) - (session.asleepDuration ?? 0)) < 300 { return true }
            tx.domains = [.sleep]
            try tx.saveSleep(session, generated: true)
            return true
        }
    }

    /// Asleep stages only. Manual entries without stages contribute their full interval.
    public func sleepIntervals(overlapping interval: DateInterval) async throws -> [DateInterval] {
        try await writer.read { db in
            let priority: SourcePriority = try db.setting(.sourcePriority)
            return try db.resolvedSleep(interval, priority).flatMap { session -> [DateInterval] in
                let stages = session.stages.filter(\.stage.isAsleep)
                if stages.isEmpty && session.origin == .manual { return [session.interval] }
                return stages.map { DateInterval(start: $0.start, end: $0.end) }
            }.filter { $0.end > interval.start && $0.start < interval.end }.sorted { $0.start < $1.start }
        }
    }
}

extension SettingKey where Value == [Int] {
    /// Days whose estimated night the user removed.
    static let dismissedEstimates = Self("sleep.dismissedEstimates", defaultValue: [])
}

private func estimateID(_ day: LocalDay) -> UUID { stableID("pulse.sleep\u{0}\(day.ordinal)") }

extension Database {
    /// The start of every recorded night, by the day it ended on.
    func nights() throws -> [LocalDay: Date] {
        let everything = DateInterval(start: instant(-62_135_596_800_000), end: instant(253_402_300_799_000))
        return DayStarts.nights(in: try resolvedSleep(everything, setting(.sourcePriority)), calendar: try timeline(),
                                usualWakeMinutes: try setting(.profile).typicalWakeMinutes)
    }

    fileprivate func sleep(_ range: DateInterval, ending: Bool) throws -> [SleepSession] {
        let filter = ending ? "s.end>=? AND s.end<?" : "s.end>=? AND s.start<?"
        let sessions: [SleepSession] = try records(
            """
            SELECT s.payload FROM sleep_session s WHERE \(filter) AND
            (s.edited OR s.source='\(SourceID.estimatedSleep.rawValue)' OR json_extract(s.payload,'$.origin')='manual' OR NOT EXISTS (
                SELECT 1 FROM sleep_session e WHERE e.edited=1 AND e.start<s.end AND e.end>s.start
                AND e.source NOT IN \(disabledSources)))
            ORDER BY s.start,s.id
            """, [ms(range.start), ms(range.end)])
        return ending ? sessions : sessions.filter { $0.end > range.start }
    }

    /// Whether a source or the user recorded the night an estimate stands for. Time in bed without sleep does not count.
    fileprivate func hasNight(insteadOf estimate: SleepSession, _ priority: SourcePriority, _ calendar: TimeZoneTimeline) throws -> Bool {
        let day = calendar.calendarDay(for: estimate.end)
        // A millisecond earlier, because a night can end exactly at midnight.
        let around = DateInterval(start: min(estimate.start, calendar.calendarStart(of: day).addingTimeInterval(-0.001)), end: max(estimate.end, calendar.calendarStart(of: day + 1)))
        return try sleep(around, ending: false).contains { session in
            !session.isEstimated && !session.isNap && priority.allows(session)
                // What the user calls a night is one, however short.
                && (session.asleepDuration ?? 0) >= (session.origin == .manual ? 1 : DayStarts.shortestNight)
                && (calendar.calendarDay(for: session.end) == day || (session.start < estimate.end && session.end > estimate.start))
        }
    }

    fileprivate func resolvedSleep(_ interval: DateInterval, _ priority: SourcePriority) throws -> [SleepSession] {
        var range = DateInterval(start: interval.start.addingTimeInterval(-0.001), end: interval.end)
        var sessions: [SleepSession]
        repeat {
            sessions = try sleep(range, ending: false).filter(priority.allows)
            let start = min(range.start, sessions.first?.start ?? range.start)
            let end = max(range.end, sessions.map(\.end).max() ?? range.end)
            if start == range.start && end == range.end { break }
            range = DateInterval(start: start, end: end)
        } while true
        // Never ranked. An estimate only counts on a day for which nothing else has a night, at whatever hours.
        var estimates = sessions.filter(\.isEstimated)
        if !estimates.isEmpty {
            let calendar = try timeline()
            estimates = try estimates.filter { try !hasNight(insteadOf: $0, priority, calendar) }
            sessions.removeAll(where: \.isEstimated)
        }
        let ranks = try sleepRanks(priority, sessions.map { $0.sourceID.rawValue })
        // Without a stated preference, a source that measured stages beats one that did not.
        let prefersStages = priority.sleepOrder == nil
        let recorded = clusters(sessions, gap: nil).flatMap { group -> [SleepSession] in
            func key(_ session: SleepSession) -> (Int, Int, Int) {
                (session.isUserEdited ? 0 : 1, session.hasStages || !prefersStages ? 0 : 1, ranks[session.sourceID.rawValue] ?? .max)
            }
            let winner = group.min { key($0) < key($1) }?.sourceID
            return group.filter { $0.sourceID == winner }
        }
        guard !estimates.isEmpty else { return recorded }
        // Only naps and time in bed can still overlap an estimate, and they are part of it.
        return (recorded.filter { session in !estimates.contains { $0.start < session.end && $0.end > session.start } } + estimates)
            .sorted { $0.start < $1.start }
    }
}

private protocol Span {
    var start: Date { get }
    var end: Date { get }
}
extension SleepSegment: Span {}
extension SleepSession: Span {}

private func clusters<T: Span>(_ sorted: [T], gap: TimeInterval?) -> [[T]] {
    var result: [[T]] = []
    var end = Date.distantPast
    for item in sorted {
        let distance = item.start.timeIntervalSince(end)
        if result.isEmpty || (gap.map { distance > $0 } ?? (distance >= 0)) { result.append([]) }
        result[result.count - 1].append(item)
        end = max(end, item.end)
    }
    return result
}

private func stableID(_ text: String) -> UUID {
    var bytes = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
    bytes[6] = (bytes[6] & 15) | 0x80
    bytes[8] = (bytes[8] & 63) | 0x80
    return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
}

private func buildSession(_ segments: [SleepSegment]) -> SleepSession? {
    guard let first = segments.first, let end = segments.map(\.end).max() else { return nil }
    let id = stableID(first.sourceID.rawValue + "\u{0}" + first.externalID)
    // Bed envelopes are metadata. Only one physiological stage may cover an instant.
    let beds = segments.filter { $0.stage == .inBed }
    let asleep = segments.filter { $0.stage.isAsleep }
    let bounds = !beds.isEmpty ? beds : asleep.isEmpty ? segments : asleep
    let lower = bounds.first?.start ?? first.start
    let upper = bounds.map(\.end).max() ?? end
    let stages = disjointStages(segments, lower, upper)
    var session = SleepSession(
        id: id, start: lower, end: upper, origin: .imported, sourceID: first.sourceID,
        timeZoneIdentifier: first.timeZoneIdentifier, stages: stages,
        hasInBedTimes: !beds.isEmpty, externalID: first.externalID)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: first.timeZoneIdentifier) ?? .gmt
    if let duration = session.asleepDuration {
        session.isNap = duration < 10800 && (9..<21).contains(calendar.component(.hour, from: lower))
    }
    return session
}

// Sweep boundaries. An explicit awake sample takes precedence over a sleep stage,
// and a named stage takes precedence over a generic asleep interval.
private func disjointStages(_ segments: [SleepSegment], _ start: Date, _ end: Date) -> [SleepStageInterval] {
    var changes: [Date: [SleepStage: Int]] = [:]
    for segment in segments where segment.stage != .inBed && segment.start < end && segment.end > start {
        changes[max(start, segment.start), default: [:]][segment.stage, default: 0] += 1
        changes[min(end, segment.end), default: [:]][segment.stage, default: 0] -= 1
    }
    let order: [SleepStage] = [.awake, .deep, .rem, .core, .asleepUnspecified]
    var active: [SleepStage: Int] = [:]
    var result: [SleepStageInterval] = []
    var previous = start
    for time in changes.keys.sorted() {
        if previous < time, let stage = order.first(where: { active[$0, default: 0] > 0 }) {
            if result.last?.stage == stage && result.last?.end == previous {
                result[result.count - 1].end = time
            } else {
                result.append(.init(stage: stage, start: previous, end: time))
            }
        }
        active.merge(changes[time] ?? [:], uniquingKeysWith: +)
        previous = time
    }
    return result
}

extension Transaction {
    // An edit can hide or reveal another source whose wake day is different.
    func markSleep(_ id: String) throws {
        try markRows(
            """
            SELECT s.start,s.end FROM sleep_session s JOIN sleep_session old
            ON s.start<old.end AND s.end>old.start WHERE old.id=?
            """, [id])
    }

    func saveSleep(_ session: SleepSession, generated: Bool) throws {
        let id = session.id.uuidString
        try markSleep(id)
        try markRows("SELECT start,end FROM sleep_session WHERE start<? AND end>?", [ms(session.end), ms(session.start)])
        try mark(session.start, session.end)
        try db.execute(
            sql: "INSERT OR REPLACE INTO sleep_session VALUES(?,?,?,?,?,?,?)",
            arguments: [
                id, session.sourceID.rawValue, ms(session.start), ms(session.end), session.isUserEdited,
                generated, try json(session),
            ])
        for (index, stage) in session.stages.enumerated() {
            try db.execute(
                sql: "INSERT INTO sleep_stage VALUES(?,?,?,?,?)",
                arguments: [id, index, stage.stage.rawValue, ms(stage.start), ms(stage.end)])
        }
    }

    func importSleep(_ segments: [SleepSegment], _ deleting: [String]) throws {
        // Bounds of what changed, per source. Only sessions near them are rebuilt.
        var affected: [String: DateInterval] = [:]
        func touch(_ source: String, _ start: Date, _ end: Date) {
            let known = affected[source] ?? DateInterval(start: start, end: end)
            affected[source] = DateInterval(start: min(known.start, start), end: max(known.end, end))
        }
        for id in Set(deleting + segments.map(\.externalID)) {
            if let row = try Row.fetchOne(db, sql: "SELECT source,start,end FROM sleep_segment WHERE external=?", arguments: [id]) {
                touch(row[0], instant(row[1]), instant(row[2]))
                try mark(instant(row[1]), instant(row[2]))
                try db.execute(sql: "DELETE FROM sleep_segment WHERE external=?", arguments: [id])
            }
        }
        for segment in segments {
            touch(segment.sourceID.rawValue, segment.start, segment.end)
            try mark(segment.start, segment.end)
            try db.execute(
                sql: "INSERT OR REPLACE INTO sleep_segment VALUES(?,?,?,?,?)",
                arguments: [
                    segment.externalID, segment.sourceID.rawValue, ms(segment.start), ms(segment.end), try json(segment),
                ])
        }
        for (source, bounds) in affected {
            // Two days of margin always contain the whole night around a change.
            let margin = 48.0 * 3600
            let raw: [SleepSegment] = try db.records(
                "SELECT payload FROM sleep_segment WHERE source=? AND start<? AND start>=? ORDER BY start,external",
                [source, ms(bounds.end.addingTimeInterval(margin)), ms(bounds.start.addingTimeInterval(-margin))])
            // A group belongs to the change when it lies within the joining gap of it.
            let near = DateInterval(start: bounds.start.addingTimeInterval(-3600), end: bounds.end.addingTimeInterval(3600))
            let groups = clusters(raw, gap: 3600).filter { group in
                (group.map(\.start).min() ?? .distantFuture) <= near.end && (group.map(\.end).max() ?? .distantPast) >= near.start
            }
            let old: [SleepSession] = try db.records(
                "SELECT payload FROM sleep_session WHERE source=? AND generated=1 AND start<=? AND end>=?",
                [source, ms(near.end), ms(near.start)])
            var existing = Dictionary(uniqueKeysWithValues: old.map { ($0.id, $0) })
            for session in groups.compactMap(buildSession) {
                if existing.removeValue(forKey: session.id) == session { continue }
                if try Bool.fetchOne(
                    db, sql: "SELECT edited FROM sleep_session WHERE id=?", arguments: [session.id.uuidString]) == true
                {
                    continue
                }
                try saveSleep(session, generated: true)
            }
            for session in existing.values {
                try markSleep(session.id.uuidString)
                try db.execute(sql: "DELETE FROM sleep_session WHERE id=?", arguments: [session.id.uuidString])
            }
        }
    }
}
