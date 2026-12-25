import Foundation
import PulseCore
@testable import PulseServices

actor HealthFixture: HealthDataSource {
    let bundleID = "app.pulse"
    let types: [HealthRecordType]
    private var pages: [HealthRecordType: [HealthPage]] = [:]
    private var failure: (HealthRecordType, Int)?
    private var blocked: CheckedContinuation<Void, Never>?
    private var shouldBlock = false
    private var sums: [Date: Double] = [:]
    private var failSums = false
    private var share = false
    private var routeError: HealthSyncError?
    private(set) var requests: [HealthRecordType: [Int]] = [:]
    private(set) var windows: [DateInterval] = []
    private(set) var exports: [UUID] = []
    private(set) var routes: [UUID] = []
    private(set) var exportedRoute: [RoutePoint] = []
    private var holdsSave = false

    init(_ types: [HealthRecordType]) { self.types = types }

    func enqueue(_ type: HealthRecordType, _ records: [HealthRecord] = [], deleted: [UUID] = [], more: Bool = false) {
        let next = (pages[type]?.count ?? 0) + 1
        pages[type, default: []].append(HealthPage(records: records, deleted: deleted,
                                                   anchor: Data([UInt8(next)]), hasMore: more))
    }

    func failOnce(_ type: HealthRecordType, at index: Int) { failure = (type, index) }
    func holdSave() { holdsSave = true }
    func hold() { shouldBlock = true }
    func release() { blocked?.resume(); blocked = nil }
    func requestAuthorization() async throws {}

    func page(for type: HealthRecordType, since: Date, anchor: Data?, limit: Int) async throws -> HealthPage {
        let index = Int(anchor?.first ?? 0)
        requests[type, default: []].append(index)
        if shouldBlock {
            shouldBlock = false
            await withCheckedContinuation { blocked = $0 }
        }
        if let (failed, at) = failure, failed == type, at == index {
            failure = nil
            throw HealthSyncError.invalidPage
        }
        if let list = pages[type], index < list.count { return list[index] }
        return HealthPage(records: [], deleted: [], anchor: anchor ?? Data([0]), hasMore: false)
    }

    func setSums(_ values: [Date: Double], failOnce: Bool = false) {
        sums = values
        failSums = failOnce
        windows = []
    }

    func hourlySums(for kind: QuantityKind, in interval: DateInterval) async throws -> [Date: Double] {
        windows.append(interval)
        if failSums {
            failSums = false
            throw HealthSyncError.invalidPage
        }
        return sums.filter { $0.key >= interval.start && $0.key < interval.end }
    }

    func failRoute(_ error: HealthSyncError?) { routeError = error }

    func route(for workout: UUID, limit: Int) async throws -> [RoutePoint] {
        routes.append(workout)
        if let routeError { throw routeError }
        return [RoutePoint(timestamp: healthDate, latitude: 1, longitude: 1, horizontalAccuracy: 5)]
    }

    func allowSharing() { share = true }
    func canShareWorkouts() async -> Bool { share }

    func save(_ workout: Workout, route: [RoutePoint]) async throws -> UUID {
        exports.append(workout.id)
        exportedRoute = route
        if holdsSave { await withCheckedContinuation { blocked = $0 } }
        return workout.id
    }
}

let healthDate = Date(timeIntervalSince1970: 1_735_689_600)
let healthWindow = DateInterval(start: healthDate.addingTimeInterval(-86_400), duration: 172_800)
let watch = HealthSource(bundle: "com.apple.health", name: "Watch", product: "Watch7,1")

func record(_ value: HealthRecord.Value, source: HealthSource = watch, start: Date = healthDate,
            duration: TimeInterval = 60, zone: String? = nil) -> HealthRecord {
    HealthRecord(id: UUID(), start: start, end: start.addingTimeInterval(duration),
                 source: source, timeZoneIdentifier: zone, value: value)
}
