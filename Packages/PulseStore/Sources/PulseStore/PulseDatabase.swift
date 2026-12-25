import Foundation
import GRDB
import PulseCore
import Synchronization

public enum StoreDomain: Sendable, CaseIterable {
    case samples, sleep, workouts, journal, summaries, devices, settings, gaps
}

/// One instance per store file. All public writes publish only after successful commit.
public final class PulseDatabase: Sendable {
    let writer: any DatabaseWriter
    let url: URL?
    private typealias Sink = AsyncStream<Set<StoreDomain>>.Continuation
    private let sinks = Mutex<[UUID: Sink]>([:])

    public init(url: URL) throws {
        let directory = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #if os(iOS)
            try FileManager.default.setAttributes(
                [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                ofItemAtPath: directory.path)
        #endif
        Self.removeStagedCopies(in: directory)
        // Run transactional DDL before switching an existing rollback-journal file to WAL.
        let queue = try DatabaseQueue(path: url.path)
        try queue.read { try Schema.validate($0) }
        let pending = try queue.read { try !Schema.migrator.hasCompletedMigrations($0) }
        if pending {
            // GRDB creates its migration ledger before the first migration transaction.
            // Stage upgrades so even a failed first migration leaves no ledger behind.
            let temporary = directory.appendingPathComponent(UUID().uuidString + Self.stagingSuffix)
            defer { try? FileManager.default.removeItem(at: temporary) }
            let staged = try DatabaseQueue(path: temporary.path)
            try queue.backup(to: staged)
            try Schema.migrator.migrate(staged)
            try staged.backup(to: queue)
            try staged.close()
        }
        try queue.close()
        self.url = url
        writer = try DatabasePool(path: url.path)
    }

    private init() throws {
        let queue = try DatabaseQueue()
        try Schema.migrator.migrate(queue)
        writer = queue
        url = nil
    }

    public static func inMemory() throws -> PulseDatabase { try PulseDatabase() }

    /// Each element contains the union of domains touched by one transaction.
    public func changes() -> AsyncStream<Set<StoreDomain>> {
        let id = UUID()
        return AsyncStream { continuation in
            sinks.withLock { $0[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                self?.sinks.withLock { $0[id] = nil }
            }
        }
    }

    deinit {
        for sink in sinks.withLock({ Array($0.values) }) { sink.finish() }
    }

    func publish(_ domains: Set<StoreDomain>) {
        guard !domains.isEmpty else { return }
        for sink in sinks.withLock({ Array($0.values) }) { sink.yield(domains) }
    }

    func write<T: Sendable>(_ domains: Set<StoreDomain>, _ body: @Sendable @escaping (Transaction) throws -> T) async throws
        -> T
    {
        let (result, changed) = try await writer.write { db in
            let tx = Transaction(db, domains)
            let value = try body(tx)
            try tx.flush()
            return (value, tx.domains)
        }
        publish(changed)
        return result
    }
}

func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }
func instant(_ value: Int64) -> Date { Date(timeIntervalSince1970: Double(value) / 1000) }

func json<T: Encodable>(_ value: T) throws -> String {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .custom { date, encoder in
        var container = encoder.singleValueContainer()
        try container.encode(ms(date))
    }
    encoder.outputFormatting = [.sortedKeys]
    return String(decoding: try encoder.encode(value), as: UTF8.self)
}

func decode<T: Decodable>(_ text: String) throws -> T {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .millisecondsSince1970
    return try decoder.decode(T.self, from: Data(text.utf8))
}

extension Database {
    func records<T: Decodable>(_ sql: String, _ args: StatementArguments = []) throws -> [T] {
        try String.fetchAll(self, sql: sql, arguments: args).map(decode)
    }

    func timeline() throws -> TimeZoneTimeline {
        let rows = try Row.fetchAll(self, sql: "SELECT * FROM timezone_change ORDER BY timestamp")
        return TimeZoneTimeline(changes: rows.map { .init(from: instant($0["timestamp"]), timeZoneIdentifier: $0["zone"]) })
    }

    /// Days as the scores count them, each beginning with its night's sleep.
    func dayTimeline() throws -> TimeZoneTimeline {
        var result = try timeline()
        result.dayStarts = DayStarts(nights: try storedNights() ?? nights(), usualWakeMinutes: try setting(.profile).typicalWakeMinutes)
        return result
    }

    /// Kept next to the sessions they come from, because every write needs them. `nil` before the first calculation.
    func storedNights() throws -> [LocalDay: Date]? {
        guard let text = try String.fetchOne(self, sql: "SELECT payload FROM settings WHERE key=?", arguments: [nightsKey]) else { return nil }
        // Days and times in turn. Recording reads this every few seconds, so it has to stay quick after years.
        let numbers: [Int64] = try decode(text)
        return Dictionary(uniqueKeysWithValues: stride(from: 0, to: numbers.count - 1, by: 2).map {
            (LocalDay(ordinal: Int(numbers[$0])), instant(numbers[$0 + 1]))
        })
    }

    func store(nights: [LocalDay: Date]) throws {
        try execute(sql: "INSERT OR REPLACE INTO settings VALUES(?,?)", arguments: [
            nightsKey, try PulseStore.json(nights.sorted { $0.key < $1.key }.flatMap { [Int64($0.key.ordinal), ms($0.value)] }),
        ])
    }
}

/// Not a preference, but this table needs no new schema, so older backups can still be restored.
private let nightsKey = "dayStarts.nights"

/// Confined to GRDB's writer, never escapes the transaction.
final class Transaction {
    let db: Database
    var domains: Set<StoreDomain>
    var days = Set<Int>()
    /// Set when something other than a sleep session may have changed which night counts.
    var affectsNights = false
    private var timeline: TimeZoneTimeline?
    private var cachedDay: (DateInterval, Int)?

    init(_ db: Database, _ domains: Set<StoreDomain>) {
        self.db = db
        self.domains = domains
    }

    func mark(_ start: Date, _ end: Date? = nil) throws {
        let last = end ?? start
        guard last >= start else { throw StoreError.invalidData }
        if let (range, day) = cachedDay, start >= range.start, last < range.end {
            days.insert(day)
            return
        }
        let clock = try timeline ?? db.dayTimeline()
        timeline = clock
        let first = clock.day(for: start)
        cachedDay = (clock.interval(for: first), first.ordinal)
        for day in DayRange(first, clock.day(for: last)).days where clock.interval(for: day).duration > 0 {
            days.insert(day.ordinal)
        }
    }

    func markRows(_ sql: String, _ args: StatementArguments = []) throws {
        let rows = try Row.fetchCursor(db, sql: sql, arguments: args)
        while let row = try rows.next() { try mark(instant(row[0]), instant(row[1])) }
    }

    /// A night that moved gives time to one day and takes it from another. Both have to be calculated again.
    private func updateNights() throws {
        guard affectsNights || domains.contains(.sleep) else { return }
        let stored = try db.storedNights(), old = stored ?? [:], new = try db.nights()
        guard new != old else { return }
        // Only `adoptDayStarts` writes them for the first time, because that is when everything else is recalculated too.
        if stored != nil { try db.store(nights: new) }
        let wake = try db.setting(.profile).typicalWakeMinutes, calendar = try db.timeline()
        var before = calendar, after = calendar
        before.dayStarts = DayStarts(nights: old, usualWakeMinutes: wake)
        after.dayStarts = DayStarts(nights: new, usualWakeMinutes: wake)
        // A night can also end a day without one early, so look at the days before it too.
        let moved = Set(Set(old.keys).union(new.keys).filter { old[$0] != new[$0] }.flatMap { day in (0...TimeZoneTimeline.reach).map { day - $0 } })
        for day in moved where before.start(of: day) != after.start(of: day) { days.formUnion([day.ordinal - 1, day.ordinal]) }
    }

    func flush() throws {
        try updateNights()
        guard !days.isEmpty else { return }
        domains.insert(.summaries)
        try db.execute(sql: "UPDATE revision SET value=value+1")
        let statement = try db.cachedStatement(sql: "INSERT OR REPLACE INTO dirty_day SELECT ?,value FROM revision")
        for day in days { try statement.execute(arguments: [day]) }
    }
}
