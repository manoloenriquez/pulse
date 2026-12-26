# PulseStore v1

Use one `PulseDatabase` per store file. The phone and demo have separate stores. A file store uses a GRDB pool in WAL mode. Its iOS directory has `completeUntilFirstUserAuthentication` protection so recording works after the first unlock. An in-memory store uses a serialized queue. PulseStore does no networking.

## Storage

Instants are signed UTC Unix milliseconds, including dates in Codable JSON. Days use the integer `LocalDay.ordinal`, except inside Codable payloads where PulseCore writes the civil date. Time ranges are half-open. `DayRange` includes both days. UUIDs are strings. A payload holds the complete Codable record, including optional fields. Indexed fields beside it are written in the same transaction.

| Table | Key | Contents and invariants |
| --- | --- | --- |
| settings | key | Typed JSON. Built-in keys are profile and sourcePriority. Missing keys use the caller's default. |
| sources | id | SourceID, optional device UUID and DataSource. Historical samples can outlive pairing. |
| devices | id | WearableDevice including capabilities, connection and battery metadata. |
| heart_rate | source, timestamp, external | Empty external ID for unkeyed samples. Contains capture origin, signal contact and quality. |
| heart_rate_minute | minute, source | UTC minute start, sum, count, minimum and maximum in bpm. Suspect samples are excluded. |
| rr_run | id | One uninterrupted chunk, unique source and external ID when supplied. Origin, recording UUID, sequence, start and end. Intervals are little-endian Float32 milliseconds, four bytes per beat. |
| quantity | id | Unique source and external ID when supplied. Values use QuantityKind.unit. Context is in the payload. |
| sleep_segment | external | Imported original by HealthKit ID, with source and bounds. |
| sleep_session | id | Session payload, edited flag and generated flag. Generated records are rebuilt from raw imports. |
| sleep_stage | session, position | Ordered physiological stages. Cascades with session deletion. |
| workout | id | Origin, family, source, time range, external ID, exported HealthKit ID and JSON including pauses, sport details and what the source originally called it. The exported ID is `watch` while an Apple Watch is about to save the workout. |
| route_point | workout, timestamp | RoutePoint. Cascades with workout deletion. |
| exercise | id | Readable slug, muscles, equipment, cue, archive and custom flags. |
| exercise_set | id | Workout, exercise, order, completion time and full set. Cascades with workout deletion. |
| workout_template | id | Template with ordered entries in JSON. |
| journal_question | id | Prompt, type, moment, unit, symbol and display preferences. |
| journal_answer | day, question | Tagged JournalValue and update date. Cascades with question deletion. |
| daily_summary | day | Full DailySummary including unavailability, provenance, algorithms and per-source history. |
| daily_value | day, metric | One row per available scalar in DailySummary.values. Optional source. A covering metric/day index serves charts. |
| dirty_day | day | Current invalidation generation. |
| revision | one internal row | Monotonic generation counter, kept across dirty mark deletion and reset. |
| sync_checkpoint | key | Opaque anchor bytes. |
| recording_gap | id | Source, interruption bounds and reason. |
| timezone_change | timestamp | IANA time zone identifier effective from this instant. First zone extends backwards. Until recorded, the timeline uses the device zone. |
| active_session | id = 1 | Optional opaque active workout snapshot. |
| grdb_migrations | identifier | GRDB migration ledger. v1 also sets SQLite user_version to 1. |

## Writes and reads

- A writer transaction batches invalidations in a set using `dayTimeline()`. The beginnings of all nights are derived data, stored in the settings row `dayStarts.nights`. A transaction that touches sleep, sources, their priority, the profile or the time zone works them out again and marks both days next to each one that moved. A database without the row, such as an old backup, gets it from `adoptDayStarts()`, which also marks every day. Replacements cover old and new bounds. Sleep marks all touched days including wake day. Each touched day receives the transaction's next revision. A matching generation permits an atomic summary and chart replacement and dirty mark removal. A stale result returns false, leaving the cache and dirty mark intact. Nil means the caller observed a clean day. The coordinator owns the 60-day look-ahead and commits against the generations it planned with, so a day that changes meanwhile is refused and planned again.
- A successful transaction publishes one domain set to each change subscriber. Failed transactions publish nothing. Subscriber termination removes its continuation.
- Anchored imports process deletions before additions and save the anchor last. Repeated source, timestamp and external ID triples leave heart rate counts unchanged. Deletion recomputes affected source minutes from surviving raw rows. Cumulative imports replace a complete window by sample start, even if the replacement is empty.
- Heart rate charts pick one enabled source per minute, then combine sums and counts. Mixed-source buckets use the derived identifier. Resting heart rate can instead select the single source covering the most minutes. Ties use priority, then SourceID. Daily quantities use sums for cumulative kinds and means otherwise. Morning values require explicit selection. Suspect samples and nonpositive HRV values are excluded.
- For each changed sleep source, sort by start and external ID and cluster gaps up to 60 minutes. Session IDs use a UUID derived from the SHA-256 digest of the source, a zero byte and the earliest segment ID. Bed bounds span the union of in-bed segments. Raw intervals remain available. Overlap resolution gives awake precedence over named stages, then unspecified sleep. A nap needs known sleep under three hours and local start in [09:00, 21:00). User edits hide overlapping imports, unless their source is switched off. For overlapping sources, resolve the complete cluster before filtering by wake time. Edited, then staged, then higher-priority wins. An estimated night (source `pulse.sleep`, external ID the source of its heart rate) is left out when its calendar day of waking has another night, or one overlaps it. Otherwise it wins its cluster. Sleep uses heart rate priority because QuantityKind has no sleep case.
- The workout list and completed-set history hide imports overlapping a tracked workout of the same family by at least 70% of the shorter duration. Runs share a family, and so do cycling, swimming, and skiing with snowboarding. Other activities use their own type. An import from a file the user chose is shown before other imports. An import that a tracked workout hides hides nothing itself. Saving or deleting a workout also marks the days of the records it overlaps, because it decides which of them counts. `countedWorkouts` and `countedSets` also leave out sources that are switched off. An exported HealthKit ID is never cleared by a later save, only by `markExported(_:as: nil)`. Direct lookup retains hidden entries. Re-imports matching an exported HealthKit ID are skipped.
- Initial migration and reset insert 96 exercises and 15 questions. Seeding ignores existing keys. Ordinary opens preserve edits and deliberate deletions.

## Maintenance

Retention uses elapsed 24-hour periods and runs in one transaction, together with the HRV values it saves. It deletes nothing and returns false while an affected day is dirty. Heart rate keeps the entire cutoff minute. R-R keeps any run touching the cutoff. Minute rollups and derived rows survive. After pruning, raw IDs and beat-level detail are unavailable for historical deletion or reconstruction.

Backup uses SQLite's backup API, closes the temporary copy in rollback-journal mode and publishes it by rename. Restore accepts the current schema only, checks the ledger, schema definitions, integrity and foreign keys in a pinned snapshot and refuses backups made in the demo. The copy is staged and its sync checkpoints removed first; the last step is SQLite's transactional backup under a writer barrier. Reset deletes user data, reseeds the catalogs, vacuums and truncates WAL. Separately exported files and system backups are outside the database.

Exports use one read snapshot. JSON streams an object keyed by entity with arrays of records. CSV writes one UTF-8 file per entity with CRLF, quoted strings, escaped quotes and spreadsheet formula protection. Dates use ISO 8601 UTC, binary fields use base64, and structured CSV cells contain JSON. Keep backups and exports private.

## Adding a migration

1. Keep the released v1 DDL fixed. Register the next identifier after v1 with its own SQL, backfill, indexes, constraints and matching user_version. Use version-specific decoding for old payloads.
2. Update the known ledger/version checks, restore compatibility, exports, reset list and documentation. Keep upgrade staging and avoid destructive fallback. An unknown newer database must fail before mutation.
3. Add a previous-version fixture with data, a failed-upgrade fixture and a backup round trip. Compare query plans for changed access paths. Run `swift build` and `swift test` from Packages/PulseStore.

## Public API

```swift
public enum StoreError: Error, Equatable { case newerSchema, invalidBackup, invalidData, invalidDestination }
public enum StoreDomain: Sendable, CaseIterable { case samples, sleep, workouts, journal, summaries, devices, settings, gaps }

public struct SettingKey<Value: Codable & Sendable>: Sendable {
    public let name: String
    public let defaultValue: Value
    public init(_ name: String, defaultValue: Value)
}
extension SettingKey where Value == UserProfile { public static let profile: Self }
extension SettingKey where Value == SourcePriority { public static let sourcePriority: Self }

public struct InsertOutcome: Sendable, Equatable {
    public let inserted: Int
    public let duplicates: Int
}

public struct DirtyDay: Sendable, Hashable {
    public let day: LocalDay
    public let generation: Int64
}

public struct ImportBatch: Sendable {
    public var key: String
    public var anchor: Data
    public var sources: [DataSource]
    public var heartRate: [HeartRateSample]
    public var rr: [RRRun]
    public var quantities: [QuantitySample]
    public var segments: [SleepSegment]
    public var workouts: [Workout]
    public var deletedExternalIDs: [String]
    public init(key: String, anchor: Data, sources: [DataSource] = [], heartRate: [HeartRateSample] = [], rr: [RRRun] = [], quantities: [QuantitySample] = [], segments: [SleepSegment] = [], workouts: [Workout] = [], deletedExternalIDs: [String] = [])
}

public final class PulseDatabase: Sendable {
    public init(url: URL) throws
    public static func inMemory() throws -> PulseDatabase
    public func changes() -> AsyncStream<Set<StoreDomain>>
    public func setting<T>(_ key: SettingKey<T>) async throws -> T
    public func setSetting<T>(_ key: SettingKey<T>, _ value: T) async throws
    public func timeZoneTimeline() async throws -> TimeZoneTimeline
    public func recordTimeZone(_ zone: TimeZone, at date: Date) async throws
    public func sources() async throws -> [DataSource]
    public func upsert(source: DataSource) async throws
    public func devices() async throws -> [WearableDevice]
    public func upsert(device: WearableDevice) async throws
    public func deleteDevice(id: UUID, deleteData: Bool) async throws
    public func insert(heartRate: [HeartRateSample]) async throws -> InsertOutcome
    public func latestHeartRate() async throws -> HeartRateSample?
    public func heartRateMinutes(in interval: DateInterval, sources: Set<SourceID>? = nil) async throws -> [HeartRateBucket]
    public func heartRateMinutes(in interval: DateInterval, priority: SourcePriority, singleSource: Bool = false) async throws -> [HeartRateBucket]
    public func heartRateBuckets(in interval: DateInterval, bucket: TimeInterval, priority: SourcePriority) async throws -> [HeartRateBucket]
    public func deleteSamples(externalIDs: [String]) async throws
    public func insert(rr: [RRRun]) async throws
    public func insert(rr: RRRun) async throws
    public func rrRuns(in interval: DateInterval, source: SourceID? = nil) async throws -> [RRRun]
    public func rrSources(in interval: DateInterval) async throws -> [SourceID]
    public func upsert(quantities: [QuantitySample]) async throws
    public func replaceQuantities(kind: QuantityKind, source: SourceID, in interval: DateInterval, with samples: [QuantitySample]) async throws
    public func quantities(kind: QuantityKind, in interval: DateInterval) async throws -> [QuantitySample]
    public func resolvedDaily(kind: QuantityKind, in interval: DateInterval, priority: SourcePriority, context: MeasurementContext? = nil) async throws -> DayInputs.ResolvedQuantity?
    public func resolvedDailyBySource(kind: QuantityKind, in interval: DateInterval) async throws -> [SourceID: Double]
    public func lastSampleDates() async throws -> [SourceID: Date]
    public func insert(gap: RecordingGap) async throws
    public func gaps(in interval: DateInterval) async throws -> [RecordingGap]
    public func importSleep(segments: [SleepSegment], deleting: [String] = []) async throws
    public func upsert(sleep: SleepSession) async throws
    public func deleteSleep(id: UUID) async throws
    public func sleepSessions(in interval: DateInterval) async throws -> [SleepSession]
    public func sleepSessions(endingIn interval: DateInterval) async throws -> [SleepSession]
    public func sleepSessions(endingIn interval: DateInterval, priority: SourcePriority) async throws -> [SleepSession]
    public func sleepIntervals(overlapping interval: DateInterval) async throws -> [DateInterval]
    public func save(workout: Workout) async throws
    public func workouts(in interval: DateInterval) async throws -> [Workout]
    public func workout(id: UUID) async throws -> Workout?
    public func deleteWorkout(id: UUID) async throws
    public func save(sets: [ExerciseSet], for id: UUID) async throws
    public func sets(for id: UUID) async throws -> [ExerciseSet]
    public func sets(exerciseID: String, limit: Int) async throws -> [ExerciseSet]
    public func route(for id: UUID) async throws -> [RoutePoint]
    public func append(route: [RoutePoint], to id: UUID) async throws
    public func exercises() async throws -> [Exercise]
    public func save(exercise: Exercise) async throws
    public func templates() async throws -> [WorkoutTemplate]
    public func save(template: WorkoutTemplate) async throws
    public func deleteTemplate(id: UUID) async throws
    public func saveActiveSession(_ data: Data?) async throws
    public func activeSession() async throws -> Data?
    public func sets(in interval: DateInterval) async throws -> [ExerciseSet]
    public func allCompletedSets(exerciseID: String) async throws -> [ExerciseSet]
    public func questions() async throws -> [JournalQuestion]
    public func save(question: JournalQuestion) async throws
    public func deleteQuestion(id: String) async throws
    public func answers(for day: LocalDay) async throws -> [JournalAnswer]
    public func answers(in range: DayRange) async throws -> [JournalAnswer]
    public func save(answer: JournalAnswer) async throws
    public func deleteAnswer(day: LocalDay, questionID: String) async throws
    public func dirtyDays() async throws -> [DirtyDay]
    public func markDirty(from day: LocalDay) async throws
    public func summaries(in range: DayRange) async throws -> [DailySummary]
    public func summary(for day: LocalDay) async throws -> DailySummary?
    public func commit(summary: DailySummary, generation: Int64?) async throws -> Bool
    public func dailyValues(metrics: Set<MetricID>, in range: DayRange) async throws -> [MetricID: [LocalDay: Double]]
    public func firstRecordedDay() async throws -> LocalDay?
    public func checkpoint(_ key: String) async throws -> Data?
    public func setCheckpoint(_ key: String, data: Data?) async throws
    public func commitImport(_ batch: ImportBatch) async throws
    public func storageUsage() async throws -> Int64
    public func trimRawData(olderThan days: Int, now: Date) async throws -> Bool
    public func deleteEverything() async throws
    public func backup(to target: URL) async throws
    public func restore(from file: URL) async throws
    public func exportJSON(to file: URL) async throws
    public func exportCSV(to directory: URL) async throws
}
```
