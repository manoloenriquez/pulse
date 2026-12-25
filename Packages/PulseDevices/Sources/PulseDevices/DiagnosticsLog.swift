import Foundation
import PulseCore

/// A bounded record of connection events, for a report the user can choose to share.
///
/// Private by construction. Entries hold only fixed vocabulary, never names, identifiers or readings.
/// Times are relative to the start of the log. The number of heartbeat intervals is left out as well,
/// because intervals divided by time would reveal the average heart rate.
public struct DiagnosticsLog: Hashable, Sendable {
    public enum Kind: String, Hashable, Sendable, Codable {
        case state, power, authorization, restored, scan, connectionFailed, linkEnded, serviceDiscoveryFailed
        case subscriptionFailed, malformedPacket, invalidHeartRate, recordingBreak, gapClosed, capability
    }

    public struct Entry: Hashable, Sendable, Codable {
        public let seconds: Double
        public let kind: Kind
        public let detail: String?
    }

    public struct Counters: Hashable, Sendable, Codable {
        public internal(set) var packets = 0
        public internal(set) var malformedPackets = 0
        public internal(set) var invalidHeartRates = 0
        public internal(set) var repeatedPackets = 0
        public internal(set) var packetsWithIntervals = 0
        public internal(set) var intervalRuns = 0
        public internal(set) var recordingBreaks: [String: Int] = [:]
        public internal(set) var linksEstablished = 0
        public internal(set) var linksEnded = 0
        public internal(set) var failedConnections = 0
        public internal(set) var averagePacketSpacing: Double?
        public internal(set) var longestPacketSpacing: Double?
    }

    public let capacity: Int
    public private(set) var counters = Counters()
    private var buffer: [Entry] = []
    private var oldest = 0
    /// Entries pushed out by newer ones.
    public private(set) var discardedEntries = 0
    private var startedAt: Date?
    private var lastPacketAt: Date?
    private var spacingCount = 0
    private var spacingTotal = 0.0

    public init(capacity: Int = 500) { self.capacity = max(1, capacity) }

    /// Oldest first.
    public var entries: [Entry] { Array(buffer[oldest...] + buffer[..<oldest]) }

    mutating func record(_ kind: Kind, _ detail: String? = nil, at date: Date) {
        let start = startedAt ?? date
        startedAt = start
        let seconds = (date.timeIntervalSince(start) * 10).rounded() / 10
        let entry = Entry(seconds: seconds, kind: kind, detail: detail)
        if buffer.count < capacity {
            buffer.append(entry)
        } else {
            buffer[oldest] = entry
            oldest = (oldest + 1) % capacity
            discardedEntries += 1
        }
    }

    mutating func count(_ update: (inout Counters) -> Void) { update(&counters) }

    mutating func countPacket(at date: Date) {
        counters.packets += 1
        if let lastPacketAt {
            let spacing = max(0, date.timeIntervalSince(lastPacketAt))
            spacingCount += 1
            spacingTotal += spacing
            counters.averagePacketSpacing = (spacingTotal / Double(spacingCount) * 100).rounded() / 100
            counters.longestPacketSpacing = max(counters.longestPacketSpacing ?? 0, (spacing * 100).rounded() / 100)
        }
        lastPacketAt = date
    }

    /// Time without a link is not packet spacing.
    mutating func linkEnded() { lastPacketAt = nil }

    func report(for snapshot: WearableSnapshot, generatedAt: Date) -> DiagnosticsReport {
        let device = snapshot.device.map { device in
            let redactor = Redactor(names: [device.name])
            return DiagnosticsReport.Device(
                type: device.kind.title,
                manufacturer: device.manufacturer.map(redactor.redact),
                model: device.model.map(redactor.redact),
                firmware: device.firmwareRevision.map(redactor.redact),
                hardware: device.hardwareRevision.map(redactor.redact),
                capabilities: device.capabilities.map(\.rawValue).sorted())
        }
        return DiagnosticsReport(
            generatedAt: generatedAt, connection: snapshot.connection.name, freshness: snapshot.freshness.rawValue,
            device: device, counters: counters, discardedEntries: discardedEntries, entries: entries)
    }
}

public struct DiagnosticsReport: Hashable, Sendable, Codable {
    public struct Device: Hashable, Sendable, Codable {
        public var type: String
        public var manufacturer: String?
        public var model: String?
        public var firmware: String?
        public var hardware: String?
        public var capabilities: [String]
    }

    public var generatedAt: Date
    public var connection: String
    public var freshness: String
    public var device: Device?
    public var counters: DiagnosticsLog.Counters
    public var discardedEntries: Int
    public var entries: [DiagnosticsLog.Entry]

    public func json() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(self)
    }

    public var text: String {
        func number(_ value: Double?) -> String { value.map { "\($0) s" } ?? "none" }
        var lines = [
            "Pulse connection report",
            "Created: \(generatedAt.formatted(.iso8601))",
            "Contains no heart rate values, names, serial numbers or Bluetooth identifiers.",
            "",
            "Connection: \(connection)",
            "Data: \(freshness)",
        ]
        if let device {
            lines.append("Sensor: \(device.type)")
            let details = [("Manufacturer", device.manufacturer), ("Model", device.model),
                           ("Firmware", device.firmware), ("Hardware", device.hardware)]
            lines += details.compactMap { label, value in value.map { "\(label): \($0)" } }
            lines.append("Demonstrated: \(device.capabilities.isEmpty ? "nothing yet" : device.capabilities.joined(separator: ", "))")
        }
        lines += [
            "",
            "Packets: \(counters.packets)",
            "Packets with heartbeat intervals: \(counters.packetsWithIntervals)",
            "Malformed: \(counters.malformedPackets)",
            "Without a valid heart rate: \(counters.invalidHeartRates)",
            "Repeated: \(counters.repeatedPackets)",
            "Average time between packets: \(number(counters.averagePacketSpacing))",
            "Longest time between packets: \(number(counters.longestPacketSpacing))",
            "Interval runs: \(counters.intervalRuns)",
            "Links established: \(counters.linksEstablished)",
            "Links ended: \(counters.linksEnded)",
            "Failed connections: \(counters.failedConnections)",
        ]
        lines += counters.recordingBreaks.sorted { $0.key < $1.key }.map { "Recording breaks, \($0.key): \($0.value)" }
        lines += ["", "Events (seconds since the log began)"]
        if discardedEntries > 0 { lines.append("\(discardedEntries) older events not kept") }
        lines += entries.map { entry in
            "+\(entry.seconds)  \(entry.kind.rawValue)" + (entry.detail.map { "  \($0)" } ?? "")
        }
        return lines.joined(separator: "\n")
    }
}

/// Removes anything that could identify one particular sensor from text that a sensor supplied.
struct Redactor: Sendable {
    var names: [String] = []
    static let replacement = "[removed]"

    func redact(_ text: String) -> String {
        var result = text
        for name in names where !name.isEmpty {
            // A name such as "Polar H10 A1B2C3D4" must not hide the model "H10", so only whole names match.
            result = result.replacingOccurrences(of: name, with: Self.replacement, options: .caseInsensitive)
        }
        result = result.replacing(
            /[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}/, with: Self.replacement)
        result = result.replacing(/(?:[0-9A-Fa-f]{2}[:\-]){5}[0-9A-Fa-f]{2}/, with: Self.replacement)
        // Serial numbers: seven or more letters and digits in a row, with at least one digit. Model names
        // ("Forerunner 965", "HRM600") and versions ("50.43.2.0") are shorter or broken up.
        return result.replacing(/[A-Za-z0-9]{7,}/) { match in
            match.output.contains(where: \.isNumber) ? Self.replacement : String(match.output)
        }
    }
}
