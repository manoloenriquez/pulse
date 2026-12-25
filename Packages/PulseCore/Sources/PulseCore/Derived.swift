import Foundation

/// How far a derived value can be trusted. `Comparable`: low < medium < high.
public enum Confidence: Int, Sendable, Codable, Comparable, CaseIterable, Hashable {
    case low = 1, medium = 2, high = 3
    public static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }
    public var title: String {
        switch self {
        case .low: "Low"
        case .medium: "Medium"
        case .high: "High"
        }
    }
}

public enum UnavailableReason: Hashable, Sendable, Codable {
    /// More nights or days are needed before a personal baseline exists.
    case calibrating(have: Int, need: Int)
    case noData
    case insufficientCoverage(fraction: Double)
    /// Inputs required for this value were not recorded; names the metrics that would unlock it.
    case missingInputs([MetricID])
    case profileIncomplete
    /// The day is still in progress and the value is only defined afterwards.
    case notYet
}

/// Attached to every derived value so that it can always be explained.
public struct Provenance: Hashable, Sendable, Codable {
    /// For example `recovery/1`.
    public var algorithm: String
    public var sourceIDs: [SourceID]
    public var computedAt: Date
    /// Share of the ideal input that was actually present, 0…1.
    public var coverage: Double
    public var confidence: Confidence
    /// Plain-language caveats, ready to display.
    public var limitations: [String]

    public init(algorithm: String, sourceIDs: [SourceID], computedAt: Date, coverage: Double,
                confidence: Confidence, limitations: [String] = []) {
        self.algorithm = algorithm
        self.sourceIDs = sourceIDs
        self.computedAt = computedAt
        self.coverage = coverage
        self.confidence = confidence
        self.limitations = limitations
    }
}

/// Either a value with its provenance, or the reason there is none. Missing never becomes zero.
public enum Derived<Value: Hashable & Sendable & Codable>: Hashable, Sendable, Codable {
    case available(Value, Provenance)
    case unavailable(UnavailableReason)

    public var value: Value? {
        if case .available(let value, _) = self { value } else { nil }
    }

    public var provenance: Provenance? {
        if case .available(_, let provenance) = self { provenance } else { nil }
    }

    public var reason: UnavailableReason? {
        if case .unavailable(let reason) = self { reason } else { nil }
    }
}

/// The user's own normal range for one metric.
public struct Baseline: Hashable, Sendable, Codable {
    public var metric: MetricID
    /// Robust centre (median) in the metric's display unit.
    public var center: Double
    /// Lower and upper edge of the typical range.
    public var lower: Double
    public var upper: Double
    /// Days that contributed.
    public var count: Int
    public var confidence: Confidence

    public init(metric: MetricID, center: Double, lower: Double, upper: Double, count: Int, confidence: Confidence) {
        self.metric = metric
        self.center = center
        self.lower = lower
        self.upper = upper
        self.count = count
        self.confidence = confidence
    }
}

/// Anything Pulse can chart, explain and deep-link to.
public enum MetricID: String, Sendable, Codable, CaseIterable, Hashable, Identifiable, CodingKeyRepresentable {
    case recovery, strain, sleep, energy, stress
    case heartRate, restingHeartRate, hrvRMSSD, hrvSDNN
    /// RMSSD from a short waking session. Never shares a baseline with overnight `hrvRMSSD`.
    case hrvMorning
    case respiratoryRate, oxygenSaturation, wristTemperature
    case steps, activeEnergy, vo2Max, bodyMass
    /// Main sleep in minutes.
    case sleepDuration
    case sleepDebt, sleepEfficiency, sleepConsistency, napMinutes, trainingLoad, strengthVolume, workoutMinutes

    public var id: String { rawValue }
}

// MARK: - Results

/// One input's effect on a score, in score points relative to the user's normal.
public struct Contribution: Hashable, Sendable, Codable, Identifiable {
    public var metric: MetricID
    /// Signed points this input moved the score away from its neutral value.
    public var points: Double
    /// Share of the total weight, 0…1, after renormalising for missing inputs.
    public var weight: Double
    public var value: Double
    public var baseline: Baseline?
    /// One sentence, ready to display.
    public var explanation: String

    public init(metric: MetricID, points: Double, weight: Double, value: Double, baseline: Baseline? = nil,
                explanation: String) {
        self.metric = metric
        self.points = points
        self.weight = weight
        self.value = value
        self.baseline = baseline
        self.explanation = explanation
    }

    public var id: MetricID { metric }
}

public enum ScoreBand: String, Sendable, Codable, Hashable, CaseIterable { case low, moderate, high }

public struct RecoveryScore: Hashable, Sendable, Codable {
    /// 0…100
    public var score: Double
    public var band: ScoreBand
    public var contributions: [Contribution]
    public var missing: [MetricID]

    public init(score: Double, band: ScoreBand, contributions: [Contribution], missing: [MetricID]) {
        self.score = score
        self.band = band
        self.contributions = contributions
        self.missing = missing
    }
}

public struct HeartRateZones: Hashable, Sendable, Codable {
    /// Lower bpm bounds of zones 1…5, ascending; zone 5 ends at `maximum`.
    public var lowerBounds: [Double]
    public var resting: Double
    public var maximum: Double
    public var isMaximumEstimated: Bool

    public init(lowerBounds: [Double], resting: Double, maximum: Double, isMaximumEstimated: Bool) {
        self.lowerBounds = lowerBounds
        self.resting = resting
        self.maximum = maximum
        self.isMaximumEstimated = isMaximumEstimated
    }

    /// 1…5, or `nil` below zone 1.
    public func zone(for bpm: Double) -> Int? {
        lowerBounds.lastIndex { bpm >= $0 }.map { $0 + 1 }
    }
}

public struct StrainScore: Hashable, Sendable, Codable {
    /// Normalised 0…100.
    public var score: Double
    /// Raw training impulse behind the score.
    public var trimp: Double
    /// Seconds in zones 1…5.
    public var zoneSeconds: [Double]
    public var averageHeartRate: Double?
    public var maximumHeartRate: Double?

    public init(score: Double, trimp: Double, zoneSeconds: [Double], averageHeartRate: Double?, maximumHeartRate: Double?) {
        self.score = score
        self.trimp = trimp
        self.zoneSeconds = zoneSeconds
        self.averageHeartRate = averageHeartRate
        self.maximumHeartRate = maximumHeartRate
    }
}

public struct TrainingLoad: Hashable, Sendable, Codable {
    /// Exponentially weighted daily TRIMP, 7-day time constant.
    public var acute: Double
    /// Exponentially weighted daily TRIMP, 28-day time constant.
    public var chronic: Double
    /// Suggested strain range for the day, on the 0…100 scale.
    public var targetLower: Double
    public var targetUpper: Double

    public init(acute: Double, chronic: Double, targetLower: Double, targetUpper: Double) {
        self.acute = acute
        self.chronic = chronic
        self.targetLower = targetLower
        self.targetUpper = targetUpper
    }
}

public struct SleepSummary: Hashable, Sendable, Codable {
    /// Main sleep; naps are counted separately.
    public var asleepMinutes: Double
    public var napMinutes: Double
    /// `nil` unless the source reported time in bed.
    public var inBedMinutes: Double?
    /// 0…1
    public var efficiency: Double?
    public var awakeMinutes: Double?
    /// Present only when a capable source supplied stages.
    public var stageMinutes: [String: Double]?
    public var bedtime: Date
    public var wakeTime: Date
    public var needMinutes: Double
    /// Main sleep as a share of need, capped at 1. Fixed at waking: later naps never change it.
    public var sufficiency: Double
    /// Local clock times in the zone where they happened, minutes after midnight, so that
    /// regularity stays correct after travel.
    public var bedtimeLocalMinutes: Double
    public var wakeLocalMinutes: Double
    /// Rolling shortfall in minutes at the end of this day, after naps.
    public var debtMinutes: Double
    /// 0…100; `nil` until enough nights exist.
    public var consistency: Double?
    /// 0…100 overall sleep score.
    public var score: Double
    public var origin: SleepOrigin
    public var sessionIDs: [UUID]

    public init(asleepMinutes: Double, napMinutes: Double, inBedMinutes: Double?, efficiency: Double?,
                awakeMinutes: Double?, stageMinutes: [String: Double]?, bedtime: Date, wakeTime: Date,
                needMinutes: Double, sufficiency: Double, bedtimeLocalMinutes: Double,
                wakeLocalMinutes: Double, debtMinutes: Double, consistency: Double?, score: Double,
                origin: SleepOrigin, sessionIDs: [UUID]) {
        self.asleepMinutes = asleepMinutes
        self.napMinutes = napMinutes
        self.inBedMinutes = inBedMinutes
        self.efficiency = efficiency
        self.awakeMinutes = awakeMinutes
        self.stageMinutes = stageMinutes
        self.bedtime = bedtime
        self.wakeTime = wakeTime
        self.needMinutes = needMinutes
        self.sufficiency = sufficiency
        self.bedtimeLocalMinutes = bedtimeLocalMinutes
        self.wakeLocalMinutes = wakeLocalMinutes
        self.debtMinutes = debtMinutes
        self.consistency = consistency
        self.score = score
        self.origin = origin
        self.sessionIDs = sessionIDs
    }
}

public struct EnergyEstimate: Hashable, Sendable, Codable {
    public struct Point: Hashable, Sendable, Codable {
        public var time: Date
        public var level: Double
        public init(time: Date, level: Double) {
            self.time = time
            self.level = level
        }
    }

    /// 0…100, rounded to 5 because the inputs do not support finer precision.
    public var level: Double
    public var startingLevel: Double
    public var curve: [Point]
    public var contributions: [Contribution]

    public init(level: Double, startingLevel: Double, curve: [Point], contributions: [Contribution]) {
        self.level = level
        self.startingLevel = startingLevel
        self.curve = curve
        self.contributions = contributions
    }
}

public struct StressEstimate: Hashable, Sendable, Codable {
    public struct Window: Hashable, Sendable, Codable {
        public var start: Date
        public var end: Date
        /// 0…100
        public var level: Double
        public init(start: Date, end: Date, level: Double) {
            self.start = start
            self.end = end
            self.level = level
        }
    }

    /// Time-weighted mean of the scored windows, 0…100.
    public var level: Double
    public var band: ScoreBand
    public var windows: [Window]
    /// Minutes left out because of physical activity.
    public var excludedActiveMinutes: Double

    public init(level: Double, band: ScoreBand, windows: [Window], excludedActiveMinutes: Double) {
        self.level = level
        self.band = band
        self.windows = windows
        self.excludedActiveMinutes = excludedActiveMinutes
    }
}

public struct HRVReading: Hashable, Sendable, Codable {
    /// Milliseconds.
    public var rmssd: Double
    public var sdnn: Double?
    /// Successive pairs that survived artifact rejection.
    public var validPairs: Int
    /// Share of beats rejected as artifacts, 0…1.
    public var artifactFraction: Double

    public init(rmssd: Double, sdnn: Double?, validPairs: Int, artifactFraction: Double) {
        self.rmssd = rmssd
        self.sdnn = sdnn
        self.validPairs = validPairs
        self.artifactFraction = artifactFraction
    }
}

/// Everything Pulse derived for one day. Persisted, charted and exported.
public struct DailySummary: Hashable, Sendable, Codable, Identifiable {
    public var day: LocalDay
    public var recovery: Derived<RecoveryScore>
    public var strain: Derived<StrainScore>
    public var load: Derived<TrainingLoad>
    public var sleep: Derived<SleepSummary>
    public var energy: Derived<EnergyEstimate>
    public var stress: Derived<StressEstimate>
    /// Scalar daily values in display units, including those imported directly.
    /// A metric without data that day has no entry.
    public var values: [MetricID: Double]
    public var valueSources: [MetricID: SourceID]
    /// HRV and resting heart rate from every source that measured them, so that a baseline can follow
    /// whichever source is chosen on a later day.
    public var sourceValues: [MetricID: [SourceID: Double]]
    public var baselines: [MetricID: Baseline]
    public var computedAt: Date

    public init(day: LocalDay, recovery: Derived<RecoveryScore> = .unavailable(.noData),
                strain: Derived<StrainScore> = .unavailable(.noData), load: Derived<TrainingLoad> = .unavailable(.noData),
                sleep: Derived<SleepSummary> = .unavailable(.noData), energy: Derived<EnergyEstimate> = .unavailable(.noData),
                stress: Derived<StressEstimate> = .unavailable(.noData), values: [MetricID: Double] = [:],
                valueSources: [MetricID: SourceID] = [:],
                sourceValues: [MetricID: [SourceID: Double]] = [:], baselines: [MetricID: Baseline] = [:],
                computedAt: Date = Date()) {
        self.day = day
        self.recovery = recovery
        self.strain = strain
        self.load = load
        self.sleep = sleep
        self.energy = energy
        self.stress = stress
        self.values = values
        self.valueSources = valueSources
        self.sourceValues = sourceValues
        self.baselines = baselines
        self.computedAt = computedAt
    }

    public var id: LocalDay { day }
}
