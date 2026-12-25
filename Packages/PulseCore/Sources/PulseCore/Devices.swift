import Foundation

public enum DeviceCapability: String, Sendable, Codable, CaseIterable, Hashable {
    case liveHeartRate, heartbeatIntervals, sensorContact, energyExpended, battery, deviceInformation
    /// Recordings stored on the device. No provider in Pulse can currently claim this.
    case historicalRecordings
}

/// What a source lets Pulse do. Derived from observed capabilities, never from a model name.
public enum OperatingMode: String, Sendable, Codable, CaseIterable, Hashable {
    case full, live, hybrid, healthKit, manual, demo
}

public struct WearableDevice: Hashable, Sendable, Codable, Identifiable {
    /// CoreBluetooth peripheral identifier; stable on this iPhone only.
    public let id: UUID
    public var name: String
    public var kind: SourceKind
    public var manufacturer: String?
    public var model: String?
    public var firmwareRevision: String?
    public var hardwareRevision: String?
    /// Capabilities the device has demonstrated, not merely advertised.
    public var capabilities: Set<DeviceCapability>
    public var batteryPercent: Int?
    public var batteryUpdatedAt: Date?
    public var lastConnectedAt: Date?
    public var lastMeasurementAt: Date?
    /// False after the user disconnects on purpose; prevents automatic reconnection.
    public var reconnectsAutomatically: Bool
    public var addedAt: Date

    public init(id: UUID, name: String, kind: SourceKind, manufacturer: String? = nil, model: String? = nil,
                firmwareRevision: String? = nil, hardwareRevision: String? = nil,
                capabilities: Set<DeviceCapability> = [], batteryPercent: Int? = nil, batteryUpdatedAt: Date? = nil,
                lastConnectedAt: Date? = nil, lastMeasurementAt: Date? = nil, reconnectsAutomatically: Bool = true,
                addedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.kind = kind
        self.manufacturer = manufacturer
        self.model = model
        self.firmwareRevision = firmwareRevision
        self.hardwareRevision = hardwareRevision
        self.capabilities = capabilities
        self.batteryPercent = batteryPercent
        self.batteryUpdatedAt = batteryUpdatedAt
        self.lastConnectedAt = lastConnectedAt
        self.lastMeasurementAt = lastMeasurementAt
        self.reconnectsAutomatically = reconnectsAutomatically
        self.addedAt = addedAt
    }

    public var sourceID: SourceID { .bluetooth(id) }
    public var source: DataSource { DataSource(id: sourceID, kind: kind, name: name, productType: model, deviceID: id) }
}
