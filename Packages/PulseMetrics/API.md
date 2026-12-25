# PulseMetrics public API

Import Foundation, PulseCore and PulseMetrics. Use the entry points below synchronously, with dates and resolved measurements supplied by the caller. See [Algorithms](../../docs/ALGORITHMS.md) for units, assumptions and validation.

## Functions and initializers

The notation below qualifies static methods by type. Call `summarize` on a `DailyMetricsEngine` instance and `add` on a mutable `StrainModel.Accumulator`.

```swift
DailyMetricsEngine.init()
DailyMetricsEngine.summarize(_ inputs: DayInputs, history: [DailySummary]) -> DailySummary
HRVAnalyzer.Options.init(minimumPairs: Int = 120, maximumArtifactFraction: Double = 0.20)
HRVAnalyzer.reading(runs: [RRRun], options: HRVAnalyzer.Options = HRVAnalyzer.Options()) -> HRVReading?
HRVAnalyzer.morning(runs: [RRRun]) -> HRVReading?
HRVAnalyzer.overnight(runs: [RRRun], sleep: SleepSession) -> HRVReading?
RestingHeartRate.estimate(buckets: [HeartRateBucket], sleep: SleepSession) -> Double?
HeartRateZoneModel.zones(profile: UserProfile, restingHeartRate: Double?, on date: Date) -> HeartRateZones?
BaselineBuilder.baseline(for metric: MetricID, source: SourceID, on day: LocalDay, history: [DailySummary], asOf: Date) -> Derived<Baseline>
BaselineBuilder.zScore(_ value: Double, against b: Baseline) -> Double?
RecoveryModel.score(today: DailySummary, history: [DailySummary]) -> Derived<RecoveryScore>
StrainModel.trimp(reserveFraction: Double, minutes: Double, sex: PhysiologicalSex) -> Double
StrainModel.score(trimp: Double) -> Double
StrainModel.Accumulator.init(zones: HeartRateZones, sex: PhysiologicalSex)
StrainModel.Accumulator.add(_ bucket: HeartRateBucket, pauses: [DateInterval] = [])
StrainModel.workoutStrain(buckets: [HeartRateBucket], pauses: [DateInterval], zones: HeartRateZones, sex: PhysiologicalSex) -> StrainScore?
StrainModel.daily(_ day: DayInputs, zones: HeartRateZones?, restingSource: SourceID? = nil) -> Derived<StrainScore>
TrainingLoadModel.load(today: DailySummary, history: [DailySummary]) -> Derived<TrainingLoad>
SleepPlanner.debt(through day: LocalDay, goalMinutes: Double, summaries: [DailySummary]) -> SleepPlanner.Debt
SleepPlanner.need(on day: LocalDay, goalMinutes: Double, history: [DailySummary]) -> Double?
SleepPlanner.consistency(through day: LocalDay, summaries: [DailySummary]) -> Double?
SleepPlanner.suggestedBedtime(wakeTime: Date, needMinutes: Double, history: [DailySummary]) -> Date?
SleepModel.evaluate(_ day: DayInputs, history: [DailySummary]) -> Derived<SleepSummary>
StressModel.evaluate(_ day: DayInputs, zones: HeartRateZones?, baselineRMSSD: Double?, restingSource: SourceID? = nil) -> Derived<StressEstimate>
EnergyModel.evaluate(_ day: DayInputs, today: DailySummary, yesterday: DailySummary?, zones: HeartRateZones?) -> Derived<EnergyEstimate>
StrengthMath.e1RM(weightKilograms kg: Double, reps: Int) -> Double?
StrengthMath.volume(sets: [ExerciseSet]) -> Double
StrengthMath.weeklyVolume(sets: [ExerciseSet], exercises: [Exercise], weekOf day: LocalDay, timeZone: TimeZone) -> [MuscleGroup: MuscleVolume]
StrengthMath.personalRecords(sets: [ExerciseSet]) -> [PersonalRecord]
StrengthMath.previousPerformance(exerciseID: String, sets: [ExerciseSet], before: Date, excluding workoutID: UUID? = nil) -> [ExerciseSet]
StrengthMath.overloadSuggestion(previous: [ExerciseSet], repRange: ClosedRange<Int> = 8...12, incrementKilograms: Double = 2.5) -> OverloadSuggestion?
InsightEngine.associations(questions: [JournalQuestion], answers: [JournalAnswer], summaries: [DailySummary], outcomes: [MetricID] = [.recovery, .sleep, .hrvRMSSD, .restingHeartRate]) -> [HabitAssociation]
CoachingEngine.recommendations(today: DailySummary, history: [DailySummary], profile: UserProfile, asOf: Date, timeZone: TimeZone = .gmt, wakeTime: Date? = nil) -> [Recommendation]
ReportBuilder.weekly(containing day: LocalDay, summaries: [DailySummary]) -> PeriodReport
ReportBuilder.monthly(containing day: LocalDay, summaries: [DailySummary]) -> PeriodReport
Statistics.median(_ values: [Double]) -> Double?
Statistics.mad(_ values: [Double]) -> Double?
Statistics.circularSD(_ minutes: [Double]) -> Double?
Statistics.ewma(_ values: [Double], timeConstant: Double) -> Double?
Statistics.welch(_ a: [Double], _ b: [Double]) -> Statistics.WelchResult?
Statistics.hedgesG(_ a: [Double], _ b: [Double]) -> Double?
Statistics.benjaminiHochberg(_ pValues: [Double]) -> [Double]
Statistics.studentTQuantile(_ probability: Double, degreesOfFreedom df: Double) -> Double?
```

## Reading results

- Inspect `Derived.value`, `provenance` and `reason` before rendering a score.
- For live strain, read `Accumulator.score: StrainScore?` and `seconds: Double`. Append only non-overlapping buckets once.
- Use `HabitAssociation.status == .finding` for findings. Show `progress` for `.notEnoughYet` and keep `.inconclusive` separate.
- Each `Recommendation` exposes `id`, `kind`, `priority`, `title`, `body`, `rule` and `evidence`.
- A `PeriodReport` contains `range`, `previousRange`, `comparisons`, `coverage` and `highlights`. Suppress comparisons whose `change` is nil.
