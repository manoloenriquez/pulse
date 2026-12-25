# Apple Health

Pulse uses the iOS HealthKit adapter only for the personal database. The demo controller
short-circuits before the availability check and never creates a store. There is no server.

## Connecting and syncing

- Call `HealthController.connect()` from the user's Connect action. It asks to read the supported
  types, workout routes and workout distance statistics. It never asks to write.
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

Watch product types take precedence. Other sources use the exact bundle identifiers
`com.garmin.connect.mobile` and `com.whoop.iphone` from Apple's [Garmin Connect lookup](https://itunes.apple.com/lookup?id=583446403)
and [WHOOP catalog search](https://itunes.apple.com/search?term=whoop&entity=software&country=us).
All other apps retain their own bundle and product under the generic Apple Health kind.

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

Imported workouts use the HealthKit UUID as both local ID and external ID. Pulse skips its
own source. PulseStore also rejects external IDs matching an exported workout. Workout
statistics remain on the workout and never generate additional daily energy samples.

Route fetches follow the workout commit. The checkpoint lists pending workout IDs until
the page finishes. Route points upsert by workout and timestamp, so interruption or a
locked phone can replay the page. Pulse reads up to eight routes and 20,000 points per
workout. An unavailable or failed route leaves the workout intact. Late route attachments
without a new workout change are not discovered automatically.

Call `await health.export(workout)` after saving the finished workout and route locally.
The engine re-reads the saved record and skips imports, simulated sources, unknown nonmanual
sources, in-flight exports and previously exported workouts. Sharing must be authorized.
Only positions inside the workout's times are sent. `stop()` waits for a running export, and a finished one is noted
even then, so no workout is written twice. The builder adds positive measured active energy and a route only with their respective
permissions. A stable sync identifier and version protect retries, including a crash before
the local exported UUID was saved. A locked export retries on activation while the controller
is alive. After termination, submitting the same saved workout again is safe.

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
