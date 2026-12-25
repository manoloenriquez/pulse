import Foundation
import PulseCore

/// One decoded Heart Rate Measurement notification (characteristic 0x2A37).
public struct HeartRateMeasurement: Hashable, Sendable {
    public enum Validity: String, Hashable, Sendable, Codable {
        case valid
        /// The sensor sent 0, which it does while it has no reading.
        case zero
        /// Outside `HeartRateMeasurement.plausibleBPM`.
        case implausible
    }

    /// Beyond any heart rate a wearable can credibly report. `RRAssembler` uses the matching interval range.
    public static let plausibleBPM: ClosedRange<Int> = 25...250

    /// As sent, even when it is not plausible. Check `validity` before using it.
    public var bpm: Int
    public var contact: SensorContact
    /// Energy since the sensor last reset its counter. The sensor stops counting at 65535.
    public var energyExpendedKilojoules: Int?
    /// R-R intervals in 1/1024 s, oldest first, exactly as sent. Never estimated from `bpm`.
    public var rrTicks: [UInt16]
    /// Bytes that did not form a complete field. The complete fields before them were kept.
    public var trailingByteCount: Int

    public init(bpm: Int, contact: SensorContact = .notSupported, energyExpendedKilojoules: Int? = nil,
                rrTicks: [UInt16] = [], trailingByteCount: Int = 0) {
        self.bpm = bpm
        self.contact = contact
        self.energyExpendedKilojoules = energyExpendedKilojoules
        self.rrTicks = rrTicks
        self.trailingByteCount = trailingByteCount
    }

    public var validity: Validity {
        if bpm == 0 { return .zero }
        return Self.plausibleBPM.contains(bpm) ? .valid : .implausible
    }

    /// Exact: a 16-bit count of 1/1024 s always fits in the 24-bit significand of `Float`.
    public var rrMilliseconds: [Float] { rrTicks.map(Self.milliseconds) }

    static func milliseconds(_ ticks: UInt16) -> Float { Float(ticks) * 1000 / 1024 }
}

public enum HeartRateParseError: Error, Hashable, Sendable {
    case empty
    case truncatedHeartRate
    case truncatedEnergyExpended
}

public enum HeartRateMeasurementParser {
    private enum Flag {
        static let wideHeartRate: UInt8 = 1 << 0
        static let contactDetected: UInt8 = 1 << 1
        static let contactSupported: UInt8 = 1 << 2
        static let energyExpended: UInt8 = 1 << 3
        static let rrIntervals: UInt8 = 1 << 4
        // Bits 5...7 are reserved and ignored.
    }

    public static func parse(_ data: Data) throws(HeartRateParseError) -> HeartRateMeasurement {
        // Copied so that offsets start at zero even when `data` is a slice.
        let bytes = [UInt8](data)
        guard let flags = bytes.first else { throw .empty }
        var offset = 1

        func word(at index: Int) -> UInt16? {
            guard index + 1 < bytes.count else { return nil }
            return UInt16(bytes[index]) | UInt16(bytes[index + 1]) << 8
        }

        let bpm: Int
        if flags & Flag.wideHeartRate != 0 {
            guard let value = word(at: offset) else { throw .truncatedHeartRate }
            bpm = Int(value)
            offset += 2
        } else {
            guard offset < bytes.count else { throw .truncatedHeartRate }
            bpm = Int(bytes[offset])
            offset += 1
        }

        // The detected bit means nothing unless the sensor also says it can detect contact.
        let contact: SensorContact = if flags & Flag.contactSupported == 0 {
            .notSupported
        } else {
            flags & Flag.contactDetected != 0 ? .detected : .notDetected
        }

        var energy: Int?
        if flags & Flag.energyExpended != 0 {
            guard let value = word(at: offset) else { throw .truncatedEnergyExpended }
            energy = Int(value)
            offset += 2
        }

        var ticks: [UInt16] = []
        if flags & Flag.rrIntervals != 0 {
            while let value = word(at: offset) {
                ticks.append(value)
                offset += 2
            }
        }
        return HeartRateMeasurement(bpm: bpm, contact: contact, energyExpendedKilojoules: energy, rrTicks: ticks,
                                    trailingByteCount: bytes.count - offset)
    }

    /// The inverse of `parse`, used by the simulator and the tests.
    static func encode(_ measurement: HeartRateMeasurement, forceWide: Bool = false) -> Data {
        var flags: UInt8 = 0
        let isWide = forceWide || measurement.bpm > 255
        if isWide { flags |= Flag.wideHeartRate }
        switch measurement.contact {
        case .notSupported: break
        case .notDetected: flags |= Flag.contactSupported
        case .detected: flags |= Flag.contactSupported | Flag.contactDetected
        }
        if measurement.energyExpendedKilojoules != nil { flags |= Flag.energyExpended }
        if !measurement.rrTicks.isEmpty { flags |= Flag.rrIntervals }

        var data = Data([flags])
        func append(_ value: UInt16) { data.append(contentsOf: [UInt8(value & 0xFF), UInt8(value >> 8)]) }
        if isWide { append(UInt16(clamping: measurement.bpm)) } else { data.append(UInt8(clamping: measurement.bpm)) }
        if let energy = measurement.energyExpendedKilojoules { append(UInt16(clamping: energy)) }
        measurement.rrTicks.forEach(append)
        return data
    }
}
