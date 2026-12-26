import Foundation

/// Stable identity of a data source. The same physical source keeps its ID across launches.
public struct SourceID: Hashable, Sendable, Codable, RawRepresentable, CustomStringConvertible, CodingKeyRepresentable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
    public var description: String { rawValue }

    public static let manual = SourceID("manual")
    /// Values Pulse derived itself.
    public static let derived = SourceID("pulse.derived")
    /// Nights Pulse worked out from heart rate because nothing else recorded them.
    public static let estimatedSleep = SourceID("pulse.sleep")
    /// Apple Health totals that HealthKit already merged across devices.
    public static let healthKitMerged = SourceID("healthkit.merged")
    /// Workout files of one brand.
    public static func file(_ kind: SourceKind) -> SourceID { SourceID("file.\(kind.rawValue)") }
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

/// Who measured something. Decides the name and the default rank of a source, nothing else.
public enum SourceKind: String, Sendable, Codable, CaseIterable, Hashable {
    case whoop
    case bluetoothHeartRate
    case appleWatch
    case garmin
    case oura, ultrahuman, coros, polar, suunto, fitbit, withings, amazfit, samsung, xiaomi, huawei, ringConn, circular, wahoo
    /// Any other app or device writing to Apple Health.
    case healthKit
    /// A workout file whose maker is not known.
    case file
    case manual
    case derived
    case simulated

    public var title: String {
        switch self {
        case .whoop: "WHOOP"
        case .bluetoothHeartRate: "Bluetooth heart rate sensor"
        case .appleWatch: "Apple Watch"
        case .garmin: "Garmin"
        case .oura: "Oura"
        case .ultrahuman: "Ultrahuman"
        case .coros: "COROS"
        case .polar: "Polar"
        case .suunto: "Suunto"
        case .fitbit: "Fitbit"
        case .withings: "Withings"
        case .amazfit: "Amazfit"
        case .samsung: "Samsung"
        case .xiaomi: "Xiaomi"
        case .huawei: "Huawei"
        case .ringConn: "RingConn"
        case .circular: "Circular"
        case .wahoo: "Wahoo"
        case .healthKit: "Apple Health"
        case .file: "Workout file"
        case .manual: "Entered by you"
        case .derived: "Calculated by Pulse"
        case .simulated: "Demo data"
        }
    }

    /// Recorded by an older version as `.healthKit`, before the brand was recognised.
    var wasOtherApp: Bool {
        switch self {
        case .oura, .ultrahuman, .coros, .polar, .suunto, .fitbit, .withings, .amazfit, .samsung, .xiaomi, .huawei,
             .ringConn, .circular, .wahoo, .file: true
        default: false
        }
    }

    /// The brand behind something in Apple Health, from the app that wrote it. An app running on an Apple Watch counts as
    /// the watch. The identifiers are those of the brands' own iPhone apps in the App Store.
    public static func writing(bundle: String, product: String?) -> SourceKind {
        if product?.hasPrefix("Watch") == true { return .appleWatch }
        return switch bundle.lowercased() {
        case "com.whoop.iphone": .whoop
        case "com.garmin.connect.mobile": .garmin
        case "com.ouraring.oura": .oura
        case "com.ultrahuman.ios": .ultrahuman
        case "com.coros.coros": .coros
        case "fi.polar.polarflow", "fi.polar.polarbeat": .polar
        case "com.sports-tracker.suunto.iphone": .suunto
        case "com.fitbit.fitbitmobile": .fitbit
        case "com.withings.wiscaleng": .withings
        case "com.huami.watch", "hm.wristband": .amazfit
        case "com.samsung.health": .samsung
        case "com.xiaomi.miwatch.pro": .xiaomi
        case "com.huawei.iossporthealth": .huawei
        case "com.gdjztech.ringconn": .ringConn
        case "com.circular.circular": .circular
        case "com.wahoofitness.fisicafitness": .wahoo
        default: .healthKit
        }
    }

    /// A kind added by a newer version reads as "Apple Health" instead of making the record unreadable.
    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .healthKit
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

    public static func file(_ kind: SourceKind) -> DataSource {
        DataSource(id: .file(kind), kind: kind, name: kind == .file ? "Workout files" : "\(kind.title) files")
    }

    /// The same source with the kind this version recognises. Sources stored by an older version gain their brand this way.
    public var recognised: DataSource {
        guard let bundleIdentifier, id.rawValue.hasPrefix("healthkit.") else { return self }
        var source = self
        source.kind = .writing(bundle: bundleIdentifier, product: productType)
        return source
    }

    public static let manual = DataSource(id: .manual, kind: .manual, name: "Entered by you")
    public static let healthKitMerged = DataSource(id: .healthKitMerged, kind: .healthKit, name: "Apple Health")
}

/// Which source wins when several measured the same thing at the same time.
/// Sources are chosen, never averaged together.
public struct SourcePriority: Sendable, Hashable, Codable {
    public static let defaultOrder: [SourceKind] = [
        .manual, .simulated, .whoop, .bluetoothHeartRate, .appleWatch, .garmin, .oura, .ultrahuman, .coros, .polar, .suunto,
        .fitbit, .withings, .amazfit, .samsung, .xiaomi, .huawei, .ringConn, .circular, .wahoo, .file, .healthKit, .derived,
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

    /// An estimated night also needs the heart rate it came from.
    public func allows(_ session: SleepSession) -> Bool {
        !disabled.contains(session.sourceID) && !(session.isEstimated && session.externalID.map { disabled.contains(SourceID($0)) } == true)
    }

    /// The order the user set for a measurement, or for sleep when `kind` is `nil`.
    public func preferred(for kind: QuantityKind?) -> [SourceKind]? { kind.map { overrides[$0] } ?? sleepOrder }

    /// Every kind, best first.
    public func order(for kind: QuantityKind?) -> [SourceKind] {
        let preferred = preferred(for: kind) ?? []
        return Self.defaultOrder.enumerated()
            .sorted { (Self.rank($0.element, in: preferred), $0.offset) < (Self.rank($1.element, in: preferred), $1.offset) }
            .map(\.element)
    }

    /// Lower ranks first. `nil` when the source is disabled.
    public func rank(of source: DataSource, for kind: QuantityKind?) -> Int? {
        disabled.contains(source.id) ? nil : Self.rank(source.kind, in: preferred(for: kind) ?? [])
    }

    /// Enabled sources, best first; ties broken by ID so the choice is stable. `kind` is `nil` for sleep.
    public func ranked(_ sources: [DataSource], for kind: QuantityKind?) -> [DataSource] {
        sources
            .compactMap { source in rank(of: source, for: kind).map { (source, $0) } }
            .sorted { ($0.1, $0.0.id.rawValue) < ($1.1, $1.0.id.rawValue) }
            .map(\.0)
    }

    /// Kinds the user listed come first. An order saved before a brand was recognised means "other apps" where it says
    /// `.healthKit`, so such a brand keeps that place instead of falling behind everything else.
    private static func rank(_ kind: SourceKind, in preferred: [SourceKind]) -> Int {
        if let index = preferred.firstIndex(of: kind) { return index }
        if kind.wasOtherApp, let index = preferred.firstIndex(of: .healthKit) { return index }
        return preferred.count + (defaultOrder.firstIndex(of: kind) ?? defaultOrder.count)
    }
}
