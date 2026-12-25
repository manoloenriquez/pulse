import Foundation
import PulseCore

/// Grants a capability only once the device has demonstrated it. Advertised services, model names and
/// flags in a packet are promises, not evidence.
public struct CapabilityDetector: Hashable, Sendable {
    public private(set) var capabilities: Set<DeviceCapability>

    /// - Parameter known: Capabilities this device demonstrated in an earlier session.
    public init(known: Set<DeviceCapability> = []) { capabilities = known }

    /// Returns true when something new was learned.
    @discardableResult
    public mutating func observe(_ measurement: HeartRateMeasurement) -> Bool {
        let before = capabilities
        if measurement.contact != .notSupported { capabilities.insert(.sensorContact) }
        guard measurement.validity == .valid, measurement.contact != .notDetected else { return capabilities != before }
        capabilities.insert(.liveHeartRate)
        if measurement.energyExpendedKilojoules != nil { capabilities.insert(.energyExpended) }
        let plausible = RRAssembler.Configuration().plausibleMilliseconds
        if measurement.rrMilliseconds.contains(where: plausible.contains) { capabilities.insert(.heartbeatIntervals) }
        return capabilities != before
    }

    @discardableResult
    public mutating func observeBattery() -> Bool { capabilities.insert(.battery).inserted }

    @discardableResult
    public mutating func observeDeviceInformation() -> Bool { capabilities.insert(.deviceInformation).inserted }
}

/// Recognizes a WHOOP band by its Bluetooth name or manufacturer text.
///
/// Used only to label the device and to pick helpful troubleshooting steps. It never grants a
/// capability and never changes how PULSE talks to the device.
public enum DeviceRecognizer {
    public static func kind(name: String?, manufacturer: String?) -> SourceKind {
        [name, manufacturer].contains { $0?.localizedCaseInsensitiveContains("whoop") == true }
            ? .whoop : .bluetoothHeartRate
    }
}
