# Architecture

Pulse is a local-first iOS 18+ app. There is no server, no account and no network request of its own (Apple Maps loads map images for routes) in the
app. All domain logic lives in Swift packages that build and test on macOS with `swift test`; the
app target holds SwiftUI, and only the code that needs iOS-only frameworks.

```
Pulse.app ── SwiftUI features, design system, HealthKit adapter, CoreLocation, ActivityKit
   │
PulseServices ── orchestration: rollups, recording, HealthKit sync logic, workouts, demo data, export
   ├── PulseMetrics ── pure functions: HRV, recovery, strain, sleep, stress, energy, insights, coaching
   ├── PulseStore ──── GRDB/SQLite persistence, migrations, backup, export
   ├── PulseDevices ── BLE parsing, connection state machine, providers, simulator, diagnostics
   └── PulseCore ───── domain types and time handling; no dependencies
PulseWidgets.appex ── reads a small snapshot file in the App Group, never the database
PulseWatch.app ────── runs a workout on the watch and mirrors it. Uses PulseCore and WatchShared, has no database
```

`PulseMetrics`, `PulseStore` and `PulseDevices` depend only on `PulseCore` and never on each other.

## Decisions

1. **Raw data is append-mostly; everything derived is recomputable.** `DailySummary` is a cache keyed
   by day and algorithm version. Changing an algorithm bumps its version and marks days dirty.
2. **Time.** Instants are stored as integer milliseconds since 1970 (UTC). A "day" exists only via
   `TimeZoneTimeline`, a persisted history of the device's time zone. Main sleep belongs to the day
   on which it ends, and the day begins with it (`DayStarts`, rule in ALGORITHMS.md). Scores and screens use
   `dayTimeline()`. Only Apple Health's hourly totals are requested by calendar day, with `timeZoneTimeline()`.
3. **Sources are chosen, never blended.** Every sample keeps its `SourceID`. Per metric and minute
   the best-ranked source with data wins (`SourcePriority`). Baselines for HRV never mix RMSSD with
   SDNN, nor two sources whose measurement method differs: a baseline is computed only from days
   whose value came from the same source as the day being scored.
4. **HealthKit cumulative totals** (steps, energy, distance, exercise time) come from
   `HKStatisticsCollectionQuery` hourly sums, because HealthKit already de-duplicates overlapping
   iPhone/Watch/Garmin samples. Summing raw samples would double count. Pulse's own writes are excluded.
   Because HealthKit reports deletions only as UUIDs, any deletion of a cumulative type re-queries
   the whole imported window and *replaces* that range, empty hours included.
5. **High-frequency storage.** Heart rate is one row per sample, unique on `(source, timestamp,
   external ID or '')`, plus a
   per-minute rollup maintained in the same transaction. R-R intervals are stored as one `Float`
   blob per uninterrupted run (exact for 1/1024 s ticks): ~4 bytes per beat instead of ~40.
6. **Missing is a value.** Derived results are `Derived<T>`: a value with provenance, or a typed
   reason. Nothing defaults to zero.
7. **Demo mode is a different database file and a different service graph.** `AppEnvironment` is
   built once per mode. The demo graph has no HealthKit adapter at all, so it cannot write to it.
8. **WHOOP uses the standard Heart Rate Service only.** See DEVICE_COMPATIBILITY.md. Pulse does not
   speak WHOOP's proprietary protocol, present credentials, or change firmware.
9. **Isolation.** Packages are `nonisolated` by default. The app target defaults to `MainActor`.
   Database access goes through GRDB's `DatabasePool` async API; heavy computation runs in
   `RollupCoordinator`, an actor. BLE state lives in an actor whose custom executor is the
   CoreBluetooth queue.
10. **File protection** is `completeUntilFirstUserAuthentication`, the strongest class that still
    allows recording while the phone is locked.

11. **Location of new raw data.** `RecordingService` (PulseServices) is the only writer of live
    sensor data. It batches beats and heart rate, closes gaps, and marks days dirty.
12. **Retention** deletes raw heart rate and beat intervals only. Minute averages, sleep, workouts and
    journal answers stay. Nightly HRV depends on raw intervals, so `trimRawData` saves the
    result of each night that loses some as a derived value, in the same transaction. Trimming marks no day
    for recalculation, deletes nothing while an affected day still waits for its own, and ends when the object
    graph is replaced.
13. **Coaching order.** `CoachingEngine` returns rule-based suggestions with their evidence. The app
    re-ranks them by the user's goals and never changes what a rule says.

14. **A running workout** is saved as one JSON record after every change and every 15 seconds, and restored on launch.
    A record that does not open stays on disk, and no other workout starts, until it opens or the user discards it.
    After a long absence the user decides whether it ended. Saving it announces no change, because no other screen
    shows it. Finishing stores the workout, sets and route and removes the session in one transaction. While an
    earlier session waits for that decision, no other workout can start.
15. **Importing a workout again** keeps the title, notes, effort and activity the user set; times and measurements
    follow the source.
16. **Any wearable, three local ways in.** Apple Health, the standard Bluetooth service and workout files. Brands are recognised
    from the app that wrote to Apple Health and get a name and a rank, no special code. No vendor clouds: they need a secret or a
    contract that an app without a server cannot hold.
17. **An activity is described by data.** `ActivityProfile` says whether it has a route, how speed is shown, which limits the
    position obeys and which values it can hold. Screens, tracking, Apple Health and files read the profile. Extra values live in
    `Workout.details`, typed by `WorkoutMetric`. An unknown activity or brand from a newer version reads as the general one.
18. **Workout files.** `WorkoutFile` decodes FIT, TCX, GPX, ZIP and gzip with fixed limits on size, count and nesting, and without a
    dependency. A file that matches a workout Pulse already shows completes it; otherwise it becomes an import of its own.
19. **The watch owns its workout.** The session runs on the watch and is mirrored with HealthKit; there is no other background
    technique. One side keeps the record: the iPhone if it takes part, otherwise Apple Health. `LinkedWearableProvider` presents the
    watch as one more live source, behind a Bluetooth sensor that is already sending.
20. **An estimated night is a source of its own, below all others.** `RollupCoordinator` writes at most one session per wake day under
    `pulse.sleep`. It is stored as an import, so older versions can still open the database. Source selection skips it as soon as
    anything else has sleep there, so nothing that arrives later has to wait for the next calculation.

## Package API contracts

These signatures are relied on across packages. Additions are fine; changes need the integrator.

### PulseStore

```swift
public final class PulseDatabase: Sendable {
    public init(url: URL) throws            // DatabasePool, WAL, migrates, sets file protection
    public static func inMemory() throws -> PulseDatabase
    public func changes() -> AsyncStream<Set<StoreDomain>>   // coalesced, after commit
}
public enum StoreDomain { case samples, sleep, workouts, journal, summaries, devices, settings, gaps }
```

Extensions on `PulseDatabase`, all `async throws`:

- Sources/devices: `upsert(source:)`, `sources()`, `upsert(device:)`, `devices()`, `deleteDevice(id:deleteData:)`
- Heart rate: `insert(heartRate:) -> InsertOutcome` (duplicates ignored; minute rollups rebuilt on deletion),
  `heartRateMinutes(in:sources:)`, `heartRateBuckets(in:bucket:priority:)` (resolved, for charts),
  `latestHeartRate()`, `deleteSamples(externalIDs:)`
- R-R: `insert(rr:)`, `rrRuns(in:source:)`, `rrSources(in:)`
- Quantities: `upsert(quantities:)`, `replaceQuantities(kind:source:in:with:)` (half-open range, atomic), `quantities(kind:in:)`, `resolvedDaily(kind:in:priority:)`
- Sleep: `importSleep(segments:deleting:)` (stores raw segments by external ID, rebuilds affected
  sessions, never overrides user-edited ones), `upsert(sleep:)`, `sleepIntervals(overlapping:)`, `sleepSessions(in:)`, `sleepSessions(endingIn:)`, `deleteSleep(id:)`
- Workouts: `save(workout:)`, `save(workout:sets:route:endsActiveSession:)` (all or nothing), `workouts(in:)` (each
  workout once), `countedWorkouts(in:)` (without disabled sources, for calculations), `workout(id:)`, `deleteWorkout(id:)`,
  `save(sets:for:)`, `sets(for:)`, `sets(exerciseID:limit:)`, `route(for:)`, `append(route:to:)`
- Strength: `exercises()`, `save(exercise:)`, `templates()`, `save(template:)`, `deleteTemplate(id:)`
- Journal: `questions()`, `save(question:)`, `deleteQuestion(id:)`, `answers(for:)`, `answers(in:)`,
  `save(answer:)`, `deleteAnswer(day:questionID:)`
- Derived: `summaries(in:)`, `summary(for:)`, `dirtyDays() -> [DirtyDay]` (day + generation),
  `commit(summary:generation:) -> Bool` (saves, and clears the dirty mark only if the generation is
  unchanged), `markDirty(from:)`. Every write of measured data marks its day dirty **in the same
  transaction**. Because baselines, debt and load look back, the coordinator recomputes from the
  earliest dirty day forward (bounded at 60 days ahead). Those dependent days are stored with generation 0
  before the work starts, so an interrupted recalculation continues at the next launch. A day last calculated
  before it was over is finished the next time
- Sync: `checkpoint(_ key:) -> Data?`, `setCheckpoint(_:data:)`, `commitImport(_ batch: ImportBatch)`
  (samples + deletions + anchor in one transaction)
- Gaps: `insert(gap:)`, `gaps(in:)`
- Settings: `setting<T: Codable>(_ key: SettingKey<T>) -> T`, `setSetting(_:_:)`
- Active workout: `saveActiveSession(_ data: Data?)`, `activeSession() -> Data?`
- Time: `recordTimeZone(_:at:)`, `timeZoneTimeline()` (days begin at midnight), `dayTimeline()` (days begin with sleep),
  `adoptDayStarts()` (once per database: works out all nights and marks every day dirty)
- Maintenance: `deleteEverything()`, `storageUsage()`, `trimRawData(olderThan:now:)`,
  `backup(to:)`, `restore(from:)` (validates, prepares a staged copy, then replaces everything in one step; refuses demo backups), `exportCSV(to:)`, `exportJSON(to:)`

### PulseMetrics

Pure, synchronous, deterministic. No clocks: "now" is always a parameter.

```swift
public enum HRVAnalyzer { static func reading(runs: [RRRun], options:) -> HRVReading?; static func overnight(runs:sleep:) -> … }
public struct DailyMetricsEngine {
    public init()
    /// `history` holds earlier summaries, ascending, most recent last; at least 60 days when available.
    public func summarize(_ inputs: DayInputs, history: [DailySummary]) -> DailySummary
}
public enum HeartRateZoneModel { static func zones(profile:restingHeartRate:on:) -> HeartRateZones? }
public enum StrengthMath { e1RM, volume, weekly muscle volume, personal records, overload suggestion }
public enum InsightEngine { static func associations(...) -> [HabitAssociation] }
public enum CoachingEngine { static func recommendations(...) -> [Recommendation] }   // each carries its evidence
public enum SleepPlanner { need, debt, consistency, suggested bedtime }
public enum ReportBuilder { weekly/monthly reports, period comparison }
```

### PulseDevices

```swift
public enum HeartRateMeasurementParser { static func parse(_ data: Data) throws(HeartRateParseError) -> HeartRateMeasurement }
public struct ConnectionMachine { mutating func handle(_ event: ConnectionEvent, at: Date) -> [ConnectionCommand] }  // pure
public protocol WearableProvider: Sendable {
    func updates() -> AsyncStream<WearableUpdate>        // snapshots, measurements, discoveries, gaps
    func startScan() async; func stopScan() async
    func connect(to id: UUID) async; func disconnect() async; func forget(_ id: UUID) async
}
```

`BluetoothWearableProvider` (CoreBluetooth) and `SimulatedWearableProvider` (deterministic replay)
drive the *same* `ConnectionMachine` and parser. The simulator emits real GATT payload bytes. `LinkedWearableProvider` wraps
the Bluetooth provider and adds a device that sends heart rate by another route.
