import Foundation

public enum DeviceDetailParseError: Error, Hashable, Sendable {
    case empty
    /// Battery levels above 100 are reserved.
    case batteryOutOfRange(Int)
    case invalidText
}

public enum BatteryLevelParser {
    /// Characteristic 0x2A19: one byte, 0 to 100 percent.
    public static func parse(_ data: Data) throws(DeviceDetailParseError) -> Int {
        guard let level = data.first else { throw .empty }
        guard level <= 100 else { throw .batteryOutOfRange(Int(level)) }
        return Int(level)
    }
}

/// The Device Information values PULSE reads. The serial number is left out on purpose: nothing needs it.
public enum DeviceInformationField: String, Hashable, Sendable, Codable, CaseIterable {
    case manufacturer, model, firmwareRevision, hardwareRevision
}

public enum DeviceInformationParser {
    /// UTF-8 text, often padded with NULs by firmware that sends a fixed-size buffer.
    public static func parse(_ data: Data) throws(DeviceDetailParseError) -> String {
        guard let text = String(validating: data, as: UTF8.self) else { throw .invalidText }
        let trimmed = text.trimmingCharacters(in: CharacterSet(charactersIn: "\0").union(.whitespacesAndNewlines))
        guard !trimmed.isEmpty else { throw .empty }
        return trimmed
    }
}
