import Foundation

public enum SleepStage: String, Sendable, Codable, CaseIterable, Hashable {
    case inBed, awake, rem, core, deep
    /// Asleep, stage unknown. The only sleeping value Pulse itself ever assigns.
    case asleepUnspecified

    public var isAsleep: Bool {
        switch self {
        case .rem, .core, .deep, .asleepUnspecified: true
        case .inBed, .awake: false
        }
    }

    /// Whether this names an actual sleep stage rather than just "asleep".
    public var isStaged: Bool { self == .rem || self == .core || self == .deep }
}

public struct SleepStageInterval: Hashable, Sendable, Codable {
    public var stage: SleepStage
    public var start: Date
    public var end: Date

    public init(stage: SleepStage, start: Date, end: Date) {
        self.stage = stage
        self.start = start
        self.end = end
    }

    public var duration: TimeInterval { max(0, end.timeIntervalSince(start)) }
}

public enum SleepOrigin: String, Sendable, Codable, Hashable {
    /// Recorded by another app or device.
    case imported
    /// Entered or corrected by the user.
    case manual
}

/// One imported sleep sample exactly as its source wrote it. Sessions are rebuilt from these, so a
/// deletion or correction of a single stage is always reflected.
public struct SleepSegment: Hashable, Sendable, Codable {
    public var externalID: String
    public var stage: SleepStage
    public var start: Date
    public var end: Date
    public var sourceID: SourceID
    public var timeZoneIdentifier: String

    public init(externalID: String, stage: SleepStage, start: Date, end: Date, sourceID: SourceID,
                timeZoneIdentifier: String) {
        self.externalID = externalID
        self.stage = stage
        self.start = start
        self.end = end
        self.sourceID = sourceID
        self.timeZoneIdentifier = timeZoneIdentifier
    }
}

public struct SleepSession: Hashable, Sendable, Codable, Identifiable {
    public let id: UUID
    /// Time in bed when the source reports it, otherwise first sleep onset to final waking.
    public var start: Date
    public var end: Date
    public var isNap: Bool
    public var origin: SleepOrigin
    public var sourceID: SourceID
    public var timeZoneIdentifier: String
    /// Non-overlapping and ascending. Empty for manual entries, where the whole span counts as asleep.
    public var stages: [SleepStageInterval]
    /// Whether `start`/`end` reflect time in bed rather than time asleep. Efficiency needs this.
    public var hasInBedTimes: Bool
    /// Minutes the user reported lying awake (manual entries only).
    public var reportedAwakeMinutes: Double?
    /// A user-edited session replaces every imported session it overlaps, including later re-imports.
    public var isUserEdited: Bool
    /// The sample this came from. For an estimated night, the source of its heart rate.
    public var externalID: String?

    public init(id: UUID = UUID(), start: Date, end: Date, isNap: Bool = false, origin: SleepOrigin,
                sourceID: SourceID, timeZoneIdentifier: String, stages: [SleepStageInterval] = [],
                hasInBedTimes: Bool = false, reportedAwakeMinutes: Double? = nil,
                isUserEdited: Bool = false, externalID: String? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.isNap = isNap
        self.origin = origin
        self.sourceID = sourceID
        self.timeZoneIdentifier = timeZoneIdentifier
        self.stages = stages
        self.hasInBedTimes = hasInBedTimes
        self.reportedAwakeMinutes = reportedAwakeMinutes
        self.isUserEdited = isUserEdited
        self.externalID = externalID
    }

    public var interval: DateInterval { DateInterval(start: start, end: max(start, end)) }
    /// Worked out by Pulse from heart rate. Stored as an import, which every version of Pulse can read.
    public var isEstimated: Bool { sourceID == .estimatedSleep }
    public var hasStages: Bool { stages.contains { $0.stage.isStaged } }

    /// `nil` when the source recorded only time in bed: being in bed is not evidence of sleep.
    public var asleepDuration: TimeInterval? {
        guard stages.contains(where: { $0.stage.isAsleep }) else {
            guard origin == .manual else { return nil }
            return max(0, interval.duration - (reportedAwakeMinutes ?? 0) * 60)
        }
        return stages.filter(\.stage.isAsleep).reduce(0) { $0 + $1.duration }
    }

    public func duration(of stage: SleepStage) -> TimeInterval {
        stages.filter { $0.stage == stage }.reduce(0) { $0 + $1.duration }
    }
}
