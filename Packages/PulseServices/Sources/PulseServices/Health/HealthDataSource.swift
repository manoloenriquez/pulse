import Foundation
import PulseCore

public enum HealthRecordType: Sendable, Hashable {
    case quantity(QuantityKind)
    case heartbeatSeries, sleep, workout

    public static let all: [Self] = [.sleep, .workout, .heartbeatSeries] + QuantityKind.allCases.map(Self.quantity)

    public var name: String {
        switch self {
        case .quantity(let kind): kind.rawValue
        case .heartbeatSeries: "heartbeatSeries"
        case .sleep: "sleep"
        case .workout: "workout"
        }
    }

    var mergedKind: QuantityKind? {
        guard case .quantity(let kind) = self, kind.isCumulative, kind != .mindfulMinutes else { return nil }
        return kind
    }
}

public struct HealthSource: Sendable {
    public let bundle: String
    public let name: String
    public let product: String?

    public init(bundle: String, name: String, product: String? = nil) {
        self.bundle = bundle
        self.name = name
        self.product = product
    }

    var dataSource: DataSource {
        let kind: SourceKind
        if product?.hasPrefix("Watch") == true {
            kind = .appleWatch
        } else {
            switch bundle.lowercased() {
            case "com.garmin.connect.mobile": kind = .garmin
            case "com.whoop.iphone": kind = .whoop
            default: kind = .healthKit
            }
        }
        return DataSource(id: .healthKit(bundle: bundle, product: product), kind: kind, name: name,
                          bundleIdentifier: bundle, productType: product)
    }
}

public struct Heartbeat: Sendable {
    let offset: TimeInterval
    let precededByGap: Bool

    public init(offset: TimeInterval, precededByGap: Bool) {
        self.offset = offset
        self.precededByGap = precededByGap
    }
}

public struct HealthWorkout: Sendable {
    public enum Event: Sendable { case pause(Date), resume(Date) }

    public var activity: ActivityType
    public var title: String?
    public var events: [Event] = []
    public var distanceMeters: Double?
    public var activeEnergyKilocalories: Double?
    public var elevationGainMeters: Double?
    public var averageHeartRate: Double?
    public var maximumHeartRate: Double?

    public init(activity: ActivityType) { self.activity = activity }
}

public struct HealthRecord: Sendable {
    public enum Value: Sendable {
        /// In QuantityKind.unit. Cumulative samples only signal which dates changed.
        case quantity(Double)
        case beats([Heartbeat])
        case sleep(SleepStage)
        case workout(HealthWorkout)
    }

    let id: UUID
    let start: Date
    let end: Date
    let source: HealthSource
    let timeZoneIdentifier: String?
    let value: Value

    public init(id: UUID, start: Date, end: Date, source: HealthSource,
                timeZoneIdentifier: String? = nil, value: Value) {
        self.id = id
        self.start = start
        self.end = end
        self.source = source
        self.timeZoneIdentifier = timeZoneIdentifier
        self.value = value
    }
}

public struct HealthPage: Sendable {
    let records: [HealthRecord]
    let deleted: [UUID]
    let anchor: Data
    let hasMore: Bool

    public init(records: [HealthRecord], deleted: [UUID], anchor: Data, hasMore: Bool) {
        self.records = records
        self.deleted = deleted
        self.anchor = anchor
        self.hasMore = hasMore
    }
}

public enum HealthSyncError: Error { case locked, invalidPage, exportFailed }

public protocol HealthDataSource: Sendable {
    var bundleID: String { get }
    var types: [HealthRecordType] { get }
    func requestAuthorization() async throws
    func page(for type: HealthRecordType, since: Date, anchor: Data?, limit: Int) async throws -> HealthPage
    /// Merged across sources, excluding this app. Keys are bucket starts aligned to interval.start.
    func hourlySums(for kind: QuantityKind, in interval: DateInterval) async throws -> [Date: Double]
    func route(for workout: UUID, limit: Int) async throws -> [RoutePoint]
    func canShareWorkouts() async -> Bool
    func save(_ workout: Workout, route: [RoutePoint]) async throws -> UUID
}

public struct SyncReport: Sendable {
    public internal(set) var records: [HealthRecordType: Int] = [:]
    public internal(set) var failed: Set<HealthRecordType> = []
    public internal(set) var hasReceivedData = false
    public internal(set) var interrupted = false
    public internal(set) var locked = false
    public internal(set) var routeFailures = 0
    public internal(set) var finished: Date = .now
    public var total: Int { records.values.reduce(0, +) }
}
