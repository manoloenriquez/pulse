import Foundation

/// A directly measured quantity. Each kind has exactly one canonical storage unit.
/// RMSSD and SDNN are different measurements and are never interchangeable.
public enum QuantityKind: String, Sendable, Codable, CaseIterable, Hashable, CodingKeyRepresentable {
    case heartRate
    case restingHeartRate
    case hrvRMSSD
    case hrvSDNN
    case respiratoryRate
    case oxygenSaturation
    case wristTemperature
    case steps
    case activeEnergy
    case basalEnergy
    case distanceWalkingRunning
    case exerciseMinutes
    case bodyMass
    case height
    case vo2Max
    case mindfulMinutes

    public var unit: CanonicalUnit {
        switch self {
        case .heartRate, .restingHeartRate: .beatsPerMinute
        case .hrvRMSSD, .hrvSDNN: .milliseconds
        case .respiratoryRate: .breathsPerMinute
        case .oxygenSaturation: .fraction
        case .wristTemperature: .degreesCelsius
        case .steps: .count
        case .activeEnergy, .basalEnergy: .kilocalories
        case .distanceWalkingRunning, .height: .meters
        case .exerciseMinutes, .mindfulMinutes: .minutes
        case .bodyMass: .kilograms
        case .vo2Max: .millilitersPerKilogramMinute
        }
    }

    /// Cumulative kinds are summed over a day; the rest are averaged or taken as the latest value.
    public var isCumulative: Bool {
        switch self {
        case .steps, .activeEnergy, .basalEnergy, .distanceWalkingRunning, .exerciseMinutes, .mindfulMinutes: true
        default: false
        }
    }
}

public enum CanonicalUnit: String, Sendable, Codable {
    case beatsPerMinute = "bpm"
    case milliseconds = "ms"
    case breathsPerMinute = "br/min"
    /// 0…1
    case fraction
    case degreesCelsius = "degC"
    case count
    case kilocalories = "kcal"
    case meters = "m"
    case minutes = "min"
    case kilograms = "kg"
    case millilitersPerKilogramMinute = "mL/kg/min"
}

public enum SampleQuality: Int, Sendable, Codable, Hashable {
    case unknown = 0
    case good = 1
    /// Kept for the record but excluded from calculations.
    case suspect = 2
}

/// The circumstances of a reading. HRV taken in different contexts is not comparable.
public enum MeasurementContext: String, Sendable, Codable, Hashable {
    case unspecified, overnight, morning
}

public enum CaptureOrigin: String, Sendable, Codable, Hashable {
    case liveBluetooth, healthKitImport, manualEntry, simulation, derived, fileImport
}

public enum SensorContact: Int, Sendable, Codable, Hashable {
    case notSupported = 0
    case notDetected = 1
    case detected = 2
}

public struct HeartRateSample: Hashable, Sendable, Codable {
    public var timestamp: Date
    public var bpm: Double
    public var sourceID: SourceID
    public var quality: SampleQuality
    public var contact: SensorContact
    public var origin: CaptureOrigin
    /// HealthKit sample UUID, when imported.
    public var externalID: String?

    public init(timestamp: Date, bpm: Double, sourceID: SourceID, quality: SampleQuality = .good,
                contact: SensorContact = .notSupported, origin: CaptureOrigin, externalID: String? = nil) {
        self.timestamp = timestamp
        self.bpm = bpm
        self.sourceID = sourceID
        self.quality = quality
        self.contact = contact
        self.origin = origin
        self.externalID = externalID
    }
}

/// An uninterrupted run of successive heartbeat intervals from one source.
///
/// Every interval in a run directly follows the previous one. Any interruption (disconnect, lost
/// skin contact, dropped notification) must start a new run, so successive differences are never
/// taken across a gap. Values are exact: n/1024 s is representable in `Float`.
public struct RRRun: Hashable, Sendable, Codable, Identifiable {
    public let id: UUID
    /// Start of the first interval.
    public var start: Date
    public var milliseconds: [Float]
    public var sourceID: SourceID
    public var origin: CaptureOrigin
    /// Links chunks of the same uninterrupted recording: chunk `sequence + 1` directly continues `sequence`.
    public var recordingID: UUID
    public var sequence: Int
    public var externalID: String?

    public init(id: UUID = UUID(), start: Date, milliseconds: [Float], sourceID: SourceID, origin: CaptureOrigin,
                recordingID: UUID = UUID(), sequence: Int = 0, externalID: String? = nil) {
        self.id = id
        self.start = start
        self.milliseconds = milliseconds
        self.sourceID = sourceID
        self.origin = origin
        self.recordingID = recordingID
        self.sequence = sequence
        self.externalID = externalID
    }

    public var duration: TimeInterval { milliseconds.reduce(0.0) { $0 + Double($1) } / 1000 }
    public var end: Date { start.addingTimeInterval(duration) }
}

public struct QuantitySample: Hashable, Sendable, Codable, Identifiable {
    /// A reading that covers more than this counts where it starts, because its middle says little about that day.
    public static let longestSpan: TimeInterval = 2 * 86_400

    /// The moment that decides which day this counts for: the start of a total, the middle of any other reading.
    public var position: Date {
        let span = end.timeIntervalSince(start)
        return kind.isCumulative || span > Self.longestSpan ? start : start + span / 2
    }

    public let id: UUID
    public var kind: QuantityKind
    public var start: Date
    public var end: Date
    /// In `kind.unit`.
    public var value: Double
    public var sourceID: SourceID
    public var quality: SampleQuality
    public var origin: CaptureOrigin
    public var context: MeasurementContext
    /// Unique per source; re-importing the same ID replaces the sample.
    public var externalID: String?

    public init(id: UUID = UUID(), kind: QuantityKind, start: Date, end: Date? = nil, value: Double,
                sourceID: SourceID, quality: SampleQuality = .good, origin: CaptureOrigin,
                context: MeasurementContext = .unspecified, externalID: String? = nil) {
        self.id = id
        self.kind = kind
        self.start = start
        self.end = end ?? start
        self.value = value
        self.sourceID = sourceID
        self.quality = quality
        self.origin = origin
        self.context = context
        self.externalID = externalID
    }
}

/// Heart rate aggregated over a fixed bucket, for one source.
public struct HeartRateBucket: Hashable, Sendable, Codable {
    public var start: Date
    public var duration: TimeInterval
    public var average: Double
    public var minimum: Double
    public var maximum: Double
    public var count: Int
    public var sourceID: SourceID

    public init(start: Date, duration: TimeInterval, average: Double, minimum: Double, maximum: Double,
                count: Int, sourceID: SourceID) {
        self.start = start
        self.duration = duration
        self.average = average
        self.minimum = minimum
        self.maximum = maximum
        self.count = count
        self.sourceID = sourceID
    }

    public var end: Date { start.addingTimeInterval(duration) }
}

public struct RecordingGap: Hashable, Sendable, Codable, Identifiable {
    public enum Reason: String, Sendable, Codable {
        case disconnected, noMeasurements, sensorContactLost, bluetoothOff, appNotRunning, userDisconnected
    }

    public let id: UUID
    public var start: Date
    public var end: Date
    public var reason: Reason
    public var sourceID: SourceID

    public init(id: UUID = UUID(), start: Date, end: Date, reason: Reason, sourceID: SourceID) {
        self.id = id
        self.start = start
        self.end = end
        self.reason = reason
        self.sourceID = sourceID
    }
}
