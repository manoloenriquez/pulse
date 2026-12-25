import Foundation

/// All measured inputs for one day, already resolved to a single source per metric and moment.
/// Assembled by the rollup coordinator, consumed by the metrics engine.
public struct DayInputs: Sendable {
    public var day: LocalDay
    public var interval: DateInterval
    /// "Now" for the calculation: `interval.end` for finished days.
    public var asOf: Date
    public var timeZone: TimeZone
    public var profile: UserProfile
    /// One-minute buckets covering `interval`, one source per minute, ascending.
    public var heartRate: [HeartRateBucket]
    /// One-minute buckets covering the main sleep, which may start before `interval`. All from one source.
    public var sleepHeartRate: [HeartRateBucket]
    /// Beat intervals recorded during the main sleep, from a single source.
    public var sleepRR: [RRRun]
    /// Beat intervals recorded while awake during `interval`, from a single source.
    public var daytimeRR: [RRRun]
    /// Sessions ending on `day`, de-duplicated across sources.
    public var sleepSessions: [SleepSession]
    /// Every span asleep or in bed that overlaps `interval`, including tonight's sleep, which belongs
    /// to tomorrow. Used to tell awake minutes from sleeping ones.
    public var asleepIntervals: [DateInterval]
    public var workouts: [Workout]
    public var sets: [ExerciseSet]
    /// Resolved daily value per kind (sum if cumulative), with its source.
    public var quantities: [QuantityKind: ResolvedQuantity]
    /// HRV and resting heart rate per source, including sources that did not win.
    public var quantitiesBySource: [QuantityKind: [SourceID: Double]]
    /// Waking RMSSD session, if the user took one today.
    public var morningHRV: ResolvedQuantity?
    /// Stretches with notable step activity, used to exclude movement from stress.
    public var activeIntervals: [DateInterval]

    public struct ResolvedQuantity: Sendable, Hashable {
        public var value: Double
        public var sourceID: SourceID
        public var sampleCount: Int
        public init(value: Double, sourceID: SourceID, sampleCount: Int) {
            self.value = value
            self.sourceID = sourceID
            self.sampleCount = sampleCount
        }
    }

    public init(day: LocalDay, interval: DateInterval, asOf: Date, timeZone: TimeZone, profile: UserProfile,
                heartRate: [HeartRateBucket] = [], sleepHeartRate: [HeartRateBucket] = [], sleepRR: [RRRun] = [],
                daytimeRR: [RRRun] = [], sleepSessions: [SleepSession] = [], asleepIntervals: [DateInterval] = [], workouts: [Workout] = [],
                sets: [ExerciseSet] = [], quantities: [QuantityKind: ResolvedQuantity] = [:],
                quantitiesBySource: [QuantityKind: [SourceID: Double]] = [:], morningHRV: ResolvedQuantity? = nil,
                activeIntervals: [DateInterval] = []) {
        self.day = day
        self.interval = interval
        self.asOf = asOf
        self.timeZone = timeZone
        self.profile = profile
        self.heartRate = heartRate
        self.sleepHeartRate = sleepHeartRate
        self.sleepRR = sleepRR
        self.daytimeRR = daytimeRR
        self.sleepSessions = sleepSessions
        self.asleepIntervals = asleepIntervals
        self.workouts = workouts
        self.sets = sets
        self.quantities = quantities
        self.quantitiesBySource = quantitiesBySource
        self.morningHRV = morningHRV
        self.activeIntervals = activeIntervals
    }
}
