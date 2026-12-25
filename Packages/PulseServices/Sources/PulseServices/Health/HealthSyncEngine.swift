import Foundation
import PulseCore
import PulseStore

public actor HealthSyncEngine {
    public typealias Progress = @Sendable (Double) async -> Void

    private let database: PulseDatabase
    private let source: any HealthDataSource
    private let now: @Sendable () -> Date
    private var running: Task<SyncReport, Never>?
    private(set) var pendingRequests = 0
    private var deadline: ContinuousClock.Instant?
    private var exports: [UUID: Task<Void, any Error>] = [:]

    public init(database: PulseDatabase, source: any HealthDataSource, now: @escaping @Sendable () -> Date = { .now }) {
        self.database = database
        self.source = source
        self.now = now
    }

    /// Waiters share the entire drain. A burst during one pass requests just one subsequent pass.
    public func sync(budget: Duration? = nil, progress: @escaping Progress = { _ in }) async -> SyncReport {
        if let running {
            // A foreground request can finish work begun by background delivery.
            if budget == nil { deadline = nil }
            pendingRequests += 1
            return await running.value
        }
        deadline = budget.map { .now + $0 }
        let task = Task {
            var report = SyncReport()
            repeat {
                await pass(&report, progress: progress)
                let repeatPass = pendingRequests > 0
                pendingRequests = 0
                if !repeatPass { break }
            } while !report.interrupted && !report.locked
            report.finished = now()
            deadline = nil
            running = nil
            return report
        }
        running = task
        return await task.value
    }

    /// Returns once nothing is read, exported or stored any more.
    public func stop() async {
        running?.cancel()
        for export in exports.values { export.cancel() }
        _ = await running?.value
        while let export = exports.values.first { _ = await export.result }
    }

    private func checkBudget() throws {
        try Task.checkCancellation()
        if let deadline, ContinuousClock.now >= deadline { throw CancellationError() }
    }

    private func pass(_ report: inout SyncReport, progress: Progress) async {
        let types = source.types
        // Whatever is imported from here on is already read in full.
        if types.contains(.workout), (try? await database.checkpoint("health.v1.workout")) == .some(nil) { try? await finishSecondReading() }
        for (index, type) in types.enumerated() {
            do {
                try checkBudget()
                try await ingest(type, report: &report)
                report.failed.remove(type)
            } catch HealthSyncError.locked {
                report.locked = true
                return
            } catch {
                if Task.isCancelled || error is CancellationError {
                    report.interrupted = true
                    return
                }
                report.failed.insert(type)
            }
            await progress(Double(index + 1) / Double(types.count))
        }
        guard types.contains(.workout) else { return }
        do {
            try await readWorkoutsAgain()
        } catch HealthSyncError.locked {
            report.locked = true
        } catch {
            if Task.isCancelled || error is CancellationError { report.interrupted = true } else { report.failed.insert(.workout) }
        }
    }

    // MARK: Second reading

    /// Earlier versions kept less about a workout than Pulse does now, and Apple Health reports each workout only once.
    /// So they are read a second time, after everything new, page by page and only for workouts that are still here.
    private struct SecondReading: Codable {
        var since: Date
        var anchor: Data?
        var isFinished = false
    }
    private static let secondReading = "health.v2.workout.again"

    /// The user was asked for more kinds of data, so workouts may now have values they did not have before.
    public func requestSecondReading() async throws { try await database.setCheckpoint(Self.secondReading, data: nil) }

    private func finishSecondReading() async throws {
        try await database.setCheckpoint(Self.secondReading, data: JSONEncoder().encode(SecondReading(since: now(), isFinished: true)))
    }

    private func readWorkoutsAgain() async throws {
        var cursor: SecondReading
        if let data = try await database.checkpoint(Self.secondReading) {
            cursor = try JSONDecoder().decode(SecondReading.self, from: data)
        } else if let first = try await database.firstHealthWorkout() {
            cursor = SecondReading(since: first)
        } else {
            return try await finishSecondReading()
        }
        let timeline = try await database.timeZoneTimeline()
        while !cursor.isFinished {
            try checkBudget()
            let page = try await source.page(for: .workout, since: cursor.since, anchor: cursor.anchor, limit: 50)
            guard !page.hasMore || cursor.anchor != page.anchor else { throw HealthSyncError.invalidPage }
            var batch = ImportBatch(key: Self.secondReading, anchor: Data())
            for record in page.records where record.source.bundle != source.bundleID {
                try record.append(to: &batch, type: .workout, timeline: timeline)
            }
            batch.updatesWorkoutsOnly = true
            cursor.anchor = page.anchor
            cursor.isFinished = !page.hasMore
            batch.anchor = try JSONEncoder().encode(cursor)
            try await database.commitImport(batch)
        }
    }

    /// Persist outstanding secondary writes alongside the anchor. Replaying a replacement or a
    /// timestamp-keyed route append after a crash is safe, even if the write already succeeded.
    private struct Cursor: Codable {
        let since: Date
        var anchor: Data?
        var received = false
        var pendingDays: DayRange?
        var pendingRoutes: [UUID] = []
        // The store requires unique external IDs. Only split series need suffixes.
        var maxRuns = 1
    }

    private func ingest(_ type: HealthRecordType, report: inout SyncReport) async throws {
        let key = "health.v1." + type.name
        let timeline = try await database.timeZoneTimeline()
        let today = timeline.day(for: now())
        let days = type == .quantity(.heartRate) ? 90 : 400
        var cursor = try await database.checkpoint(key).map { try JSONDecoder().decode(Cursor.self, from: $0) }
            ?? Cursor(since: timeline.start(of: today - (days - 1)))
        if cursor.received { report.hasReceivedData = true }
        let limit = switch type {
        case .workout: 16
        case .heartbeatSeries: 32
        default: 500
        }
        if !cursor.pendingRoutes.isEmpty {
            try await routes(&cursor, key: key, report: &report)
        }
        while true {
            try checkBudget()
            let page = try await source.page(for: type, since: cursor.since, anchor: cursor.anchor, limit: limit)
            try checkBudget()
            guard !page.hasMore || cursor.anchor != page.anchor else { throw HealthSyncError.invalidPage }
            let records = page.records.filter { $0.source.bundle != source.bundleID }
            var batch = ImportBatch(key: key, anchor: Data())
            if type.mergedKind != nil {
                if !records.isEmpty || !page.deleted.isEmpty {
                    let floor = timeline.day(for: cursor.since)
                    let earliest = page.deleted.isEmpty ? today - 6 : floor
                    let first = records.reduce(earliest) { min($0, timeline.day(for: $1.start)) }
                    let last = records.reduce(today) { max($0, timeline.day(for: $1.end)) }
                    cursor.pendingDays = DayRange(min(cursor.pendingDays?.first ?? first, first),
                                                  max(cursor.pendingDays?.last ?? last, last))
                    batch.sources = [.healthKitMerged]
                }
            } else {
                batch.deletedExternalIDs = page.deleted.map(\.uuidString)
                if type == .heartbeatSeries, cursor.maxRuns > 1 {
                    for id in page.deleted {
                        batch.deletedExternalIDs += (1..<cursor.maxRuns).map { "\(id.uuidString).\($0)" }
                    }
                }
                var sources: [SourceID: DataSource] = [:]
                for record in records {
                    let source = record.source.dataSource
                    sources[source.id] = source
                    let prior = batch.rr.count
                    try record.append(to: &batch, type: type, timeline: timeline)
                    cursor.maxRuns = max(cursor.maxRuns, batch.rr.count - prior)
                }
                batch.sources = Array(sources.values)
                cursor.pendingRoutes = batch.workouts.map(\.id)
            }
            if cursor.anchor != page.anchor || !page.records.isEmpty || !page.deleted.isEmpty {
                cursor.received = cursor.received || !records.isEmpty
                cursor.anchor = page.anchor
                batch.anchor = try JSONEncoder().encode(cursor)
                try await database.commitImport(batch)
            }
            if cursor.received { report.hasReceivedData = true }
            report.records[type, default: 0] += records.count
            if !cursor.pendingRoutes.isEmpty {
                try await routes(&cursor, key: key, report: &report)
            }
            if !page.hasMore { break }
        }
        if let kind = type.mergedKind {
            try await refresh(kind, cursor: &cursor, key: key, timeline: timeline)
        }
    }

    private func routes(_ cursor: inout Cursor, key: String, report: inout SyncReport) async throws {
        for id in cursor.pendingRoutes {
            try checkBudget()
            // The store also skips imports matching an exported UUID.
            guard try await database.workout(id: id)?.origin == .imported else { continue }
            do {
                let points = try await source.route(for: id, limit: 20_000)
                try checkBudget()
                if !points.isEmpty { try await database.append(route: points, to: id) }
            } catch HealthSyncError.locked {
                throw HealthSyncError.locked
            } catch {
                try checkBudget()
                report.routeFailures += 1
            }
        }
        cursor.pendingRoutes = []
        try await database.setCheckpoint(key, data: JSONEncoder().encode(cursor))
    }

    private func refresh(_ kind: QuantityKind, cursor: inout Cursor, key: String,
                         timeline: TimeZoneTimeline) async throws {
        while let range = cursor.pendingDays {
            try checkBudget()
            // Coalesce whole-hour days, including 23/25-hour days. A fractional offset change
            // needs its own query, so the next midnight becomes a fresh bucket boundary.
            var last = range.first
            func whole(_ day: LocalDay) -> Bool {
                timeline.interval(for: day).duration.truncatingRemainder(dividingBy: 3600) == 0
            }
            if whole(last) {
                while last < min(range.last, range.first + 13), whole(last + 1) { last = last + 1 }
            }
            let interval = timeline.interval(for: DayRange(range.first, last))
            if interval.duration > 0 {
                let sums = try await source.hourlySums(for: kind, in: interval)
                try checkBudget()
                let samples = sums.map { start, value in
                    QuantitySample(kind: kind, start: start, end: min(interval.end, start.addingTimeInterval(3600)),
                                   value: value, sourceID: .healthKitMerged, origin: .healthKitImport)
                }
                try await database.replaceQuantities(kind: kind, source: .healthKitMerged, in: interval, with: samples)
            }
            cursor.pendingDays = last == range.last ? nil : DayRange(last + 1, range.last)
            try await database.setCheckpoint(key, data: JSONEncoder().encode(cursor))
        }
    }

    public func export(_ workout: Workout, enabled: Bool, isDemo: Bool) async throws {
        guard enabled, !isDemo, workout.origin != .imported, workout.exportedHealthKitID == nil,
              exports[workout.id] == nil else { return }
        let id = workout.id
        let task = Task {
            defer { exports[id] = nil }
            try await export(id)
        }
        exports[id] = task
        try await task.value
    }

    private func export(_ id: UUID) async throws {
        guard let saved = try await database.workout(id: id), saved.origin != .imported,
              saved.exportedHealthKitID == nil, saved.end > saved.start else { return }
        // Workouts recorded or entered in Pulse carry no device source. Only a simulated one must never leave.
        let kind = try await database.sources().first { $0.id == saved.sourceID }?.kind
        guard kind != .simulated, await source.canShareWorkouts() else { return }
        // Never a position from outside the workout, whatever is stored.
        let route = try await database.route(for: id).filter { (saved.start...saved.end).contains($0.timestamp) }
        try Task.checkCancellation()
        let exported = try await source.save(saved, route: route)
        // It is in Apple Health now and must not be written twice, so a cancellation cannot stop this.
        try await Task { [database] in try await database.markExported(id, as: exported.uuidString) }.value
    }
}
