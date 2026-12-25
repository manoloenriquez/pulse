import Foundation

/// Stable identity of a data source. The same physical source keeps its ID across launches.
public struct SourceID: Hashable, Sendable, Codable, RawRepresentable, CustomStringConvertible, CodingKeyRepresentable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    public static let manual = SourceID("manual")
    /// Values PULSE derived itself.
    public static let derived = SourceID("pulse.derived")
    /// Apple Health totals that HealthKit already merged across devices.
    public static let healthKitMerged = SourceID("healthkit.merged")
    public static func bluetooth(_ peripheral: UUID) -> SourceID { SourceID("ble.\(peripheral.uuidString)") }
    public static func healthKit(bundle: String, product: String?) -> SourceID {
        SourceID("healthkit.\(bundle)" + (product.map { "/\($0)" } ?? ""))
    }

    public init(from decoder: any Decoder) throws {
        rawValue = try decoder.singleValueContainer().decode(String.self)
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

public enum SourceKind: String, Sendable, Codable, CaseIterable, Hashable {
    case whoop
    case bluetoothHeartRate
    case appleWatch
    case garmin
    /// Any other app or device writing to Apple Health.
    case healthKit
    case manual
    case derived
    case simulated

    public var title: String {
        switch self {
        case .whoop: "WHOOP"
        case .bluetoothHeartRate: "Bluetooth heart rate sensor"
        case .appleWatch: "Apple Watch"
        case .garmin: "Garmin"
        case .healthKit: "Apple Health"
        case .manual: "Entered by you"
        case .derived: "Calculated by PULSE"
        case .simulated: "Demo data"
        }
    }
}

public struct DataSource: Hashable, Sendable, Codable, Identifiable {
    public let id: SourceID
    public var kind: SourceKind
    public var name: String
    public var bundleIdentifier: String?
    public var productType: String?
    public var deviceID: UUID?

    public init(id: SourceID, kind: SourceKind, name: String, bundleIdentifier: String? = nil,
                productType: String? = nil, deviceID: UUID? = nil) {
        self.id = id
        self.kind = kind
        self.name = name
        self.bundleIdentifier = bundleIdentifier
        self.productType = productType
        self.deviceID = deviceID
    }

    public static let manual = DataSource(id: .manual, kind: .manual, name: "Entered by you")
    public static let healthKitMerged = DataSource(id: .healthKitMerged, kind: .healthKit, name: "Apple Health")
}

/// Which source wins when several measured the same thing at the same time.
/// Sources are chosen, never averaged together.
public struct SourcePriority: Sendable, Hashable, Codable {
    public static let defaultOrder: [SourceKind] = [
        .manual, .simulated, .whoop, .bluetoothHeartRate, .appleWatch, .garmin, .healthKit, .derived,
    ]

    /// Per-metric overrides, most preferred first. Kinds left out rank after those listed.
    public var overrides: [QuantityKind: [SourceKind]]
    /// Preferred order for sleep, which is recorded as sessions rather than quantities.
    /// `nil` prefers whichever source measured sleep stages.
    public var sleepOrder: [SourceKind]?
    /// Sources the user has switched off entirely.
    public var disabled: Set<SourceID>

    public init(overrides: [QuantityKind: [SourceKind]] = [:], sleepOrder: [SourceKind]? = nil, disabled: Set<SourceID> = []) {
        self.overrides = overrides
        self.sleepOrder = sleepOrder
        self.disabled = disabled
    }

    public func order(for kind: QuantityKind) -> [SourceKind] {
        let preferred = overrides[kind] ?? []
        return preferred + Self.defaultOrder.filter { !preferred.contains($0) }
    }

    /// Lower ranks first. `nil` when the source is disabled.
    public func rank(of source: DataSource, for kind: QuantityKind) -> Int? {
        guard !disabled.contains(source.id) else { return nil }
        return order(for: kind).firstIndex(of: source.kind) ?? Int.max
    }

    /// Enabled sources, best first; ties broken by ID so the choice is stable.
    public func ranked(_ sources: [DataSource], for kind: QuantityKind) -> [DataSource] {
        ranked(sources, by: order(for: kind))
    }

    public func rankedForSleep(_ sources: [DataSource]) -> [DataSource] {
        let preferred = sleepOrder ?? []
        return ranked(sources, by: preferred + Self.defaultOrder.filter { !preferred.contains($0) })
    }

    private func ranked(_ sources: [DataSource], by order: [SourceKind]) -> [DataSource] {
        sources
            .filter { !disabled.contains($0.id) }
            .map { ($0, order.firstIndex(of: $0.kind) ?? Int.max) }
            .sorted { ($0.1, $0.0.id.rawValue) < ($1.1, $1.0.id.rawValue) }
            .map(\.0)
    }
}
