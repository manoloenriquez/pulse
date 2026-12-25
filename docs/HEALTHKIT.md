# Apple Health

Pulse uses the iOS HealthKit adapter only for the personal database. The demo controller
short-circuits before the availability check and never creates a store. There is no server.

## Connecting and syncing

- Call `HealthController.connect()` from the user's Connect action. It asks to read the supported
  types, workout routes and workout distance statistics. It never asks to write.
- iOS 27 adds a question about how far back Pulse may read. Choose all recorded data for history; with the past 30 days,
  older records look as if they did not exist. HealthKit does not tell the app which was chosen.
- Types that a new version reads for the first time are offered once in Train and under Settings. Nothing asks by itself.
- Call `enableExport()` when the user turns on workout export. Only then does Pulse ask to save
  workouts, routes, distance and active energy, so nobody grants write access they did not ask for.
- Bind to `status`, `lastSync`, `lastReport`, `emptyMessage` and `exportError`. Show `emptyMessage`
  when present. HealthKit keeps read decisions private. A successful request can return no readable
  samples. An empty incremental page after a previous import is normal.
- `AppServices.start` installs observer queries on every connected launch. Pulse requests hourly
  delivery where available. iOS controls the frequency. Observer work checks an 18-second budget
  between requests. A separate 20-second timeout acknowledges delivery even if a query stalls.
  A lock protects the one-shot Objective-C completion, which has no Sendable annotation.
- `AppModel.becameActive` calls `sync()`. This finishes interrupted imports and retries protected
  data after unlock. `stop()` tears down the graph. `disconnect()` also turns off background
  delivery and saving workouts, and leaves local data intact. Connecting again never sends workouts
  without a new decision. The user can change access in the Health app.
- `HealthSyncEngine.sync(budget:progress:)` serializes passes. Calls arriving during a pass share
  one following pass. Progress is a fraction of types processed in the current pass. `SyncReport`
  counts non-Pulse additions read per type, including updates and cumulative change signals.
  It records failed types, route failures, interruption, lock state and finish time. Other types
  continue on a type-specific failure. No sample values or identifiers go to logs.

## Storage and replay

Each type has a versioned checkpoint containing a fixed query start and a securely archived
HKQueryAnchor. The first query includes today and the preceding 399 local days for a year of
history with baseline context. Heart rate starts with 90 days to bound initial high-frequency
work while covering the 60-day lookback. There is no older heart rate backfill. The start stays
fixed for subsequent queries. Pulse requests at most 500 changes per page, 32 heartbeat series
or 16 workouts. PulseStore commits deletions, samples and the checkpoint together.

Discrete quantities keep canonical units and source identity. SDNN and RMSSD have separate
queries and storage. RMSSD requires iOS 27. Mindful sessions store elapsed minutes. Sleep
keeps all raw stages, including time in bed, using the metadata time zone or the historical
device zone. PulseStore builds sessions. A heartbeat gap starts a fresh recording. The first
run uses the series UUID, later runs use numbered suffixes. The checkpoint keeps the largest
run count so one series deletion can remove all its runs without a separate index.

Watch product types take precedence. Other sources are recognised by the exact bundle identifiers of the brands' iPhone apps, as
Apple's App Store catalogue lists them (`SourceKind.writing(bundle:product:)`, for example the
[Garmin Connect lookup](https://itunes.apple.com/lookup?id=583446403)). All other apps retain their own bundle and product under
the generic Apple Health kind. Sources stored by an older version are recognised again at every launch.

### Cumulative quantities

Steps, active and basal energy, walking/running distance and exercise minutes use HealthKit's
merged cumulative sums with Pulse's source excluded. Raw quantities signal changes only.
Additions refresh the last seven local days to cover late device syncs, extending the range
to cover every newly received sample. UUID-only deletions refresh the whole imported window
because the deleted hour is unknown. The checkpoint stores the outstanding range before
advancing to another page.

After paging, each replacement covers at most 14 local days including empty buckets. Buckets
start at a timeline midnight and advance by elapsed hours. DST days have 23 or 25 buckets.
A fractional offset change gets its own query and a final shorter bucket. The next day
restarts at its actual midnight. The replacement and clearing its pending range are separate
transactions. A crash between them replays the same replacement safely.

## Workouts

A workout's own statistics fill its details: cadence, power, speed, strokes, flights climbed and laps, each only where the activity
has a use for it. The activity a watch app wrote is read from Pulse's own metadata key where Apple Health has no exact kind.
Rows of the first version are read a second time in a separate pass, which changes nothing the user edited.

Imported workouts use the HealthKit UUID as both local ID and external ID. Pulse skips its
own source. PulseStore also rejects external IDs matching an exported workout. Workout
statistics remain on the workout and never generate additional daily energy samples.

Route fetches follow the workout commit. The checkpoint lists pending workout IDs until
the page finishes. Route points upsert by workout and timestamp, so interruption or a
locked phone can replay the page. Pulse reads up to eight routes and 20,000 points per
workout. An unavailable or failed route leaves the workout intact. Late route attachments
without a new workout change are not discovered automatically.

Call `await health.export(workout)` after saving the finished workout and route locally.
The engine re-reads the saved record and skips imports, simulated sources,
in-flight exports and previously exported workouts. Sharing must be authorized.
Only positions inside the workout's times are sent. `stop()` waits for a running export, and a finished one is noted
even then, so no workout is written twice. The builder adds positive measured active energy and a route only with their respective
permissions. A stable sync identifier and version protect retries, including a crash before
the local exported UUID was saved. A locked export retries on activation while the controller
is alive. After termination, submitting the same saved workout again is safe.

## The watch

The watch app owns an `HKWorkoutSession` with its `HKLiveWorkoutBuilder` and mirrors the session to the iPhone
(`startMirroringToCompanionDevice`). `WatchLink` receives it. The handler is set at every launch, because a mirrored session
is offered only once and may start Pulse in the background.

- Pause, continue and end travel as the state of the shared session. Heart rate and a few notes travel as `WatchMessage`.
- A mirrored session says little about itself, so the iPhone decides nothing until the watch has described its workout. Once joined,
  both sides name the iPhone's workout in every message that concerns its end, and events of an older session are ignored.
- `SharedWorkout` notes in the preferences how each shared workout ended until the watch has answered. A watch that returns late is
  told to end at the stored time, or to discard a workout it had not joined yet, which the iPhone then saved itself.
- The iPhone joins if its own workout has the same Apple Health activity type. It then keeps the record; the watch saves to Apple
  Health. The record is marked `watch` until the watch reports the identifier of the saved workout, so it is never written twice
  and its copy is not imported. If the watch could not save, the mark is removed and the iPhone's own export applies.
- What matters is repeated until the other side shows that it arrived: what the watch is doing, that it belongs to a workout on
  the iPhone, and that this workout is over. The end on the watch also travels as a `WatchConnectivity` delivery, which waits until the
  iPhone is in reach and works while Pulse is closed there.
- The watch writes the identifier of the iPhone's record into its copy (`PulseWorkoutID`). An iPhone that knows the record never
  imports the copy, not even after the record was deleted. A freshly installed Pulse does.
- The watch copy is a different source than the iPhone app, so an unjoined workout is imported like any other.
- watchOS reports a started link even when the iPhone is out of reach. Only a message that arrives proves the link, so the
  watch keeps trying every 30 seconds.
- During an outdoor workout the watch app holds a `CLBackgroundActivitySession`, so the route continues with the wrist down. It ends
  with the workout.
- The watch asks for its own permission, on the watch, at the first workout.

## Verification

Run `swift test --filter Health` from `Packages/PulseServices`. Regenerate with `xcodegen generate`
and build the Pulse scheme for a generic iOS Simulator. On a signed iPhone, check the following.

1. Connect with no readable data, then enable selected reads in Health and sync again.
2. Compare a Watch and iPhone day against Health, including a DST transition and a deletion.
   Confirm SDNN on iOS 18 and separate RMSSD on iOS 27.
3. Add a workout with pauses and a route. Check partial permissions and an interrupted sync.
4. Test background changes, lock, unlock, relaunch and disconnect. Confirm local history remains.
5. Export one recorded workout twice. Check for a single workout, route and energy entry,
   then verify that syncing adds no Pulse copies. Repeat with export off and in demo mode.
6. With an Apple Watch, work through part 11 of [PHYSICAL_DEVICE_TESTING.md](PHYSICAL_DEVICE_TESTING.md).
