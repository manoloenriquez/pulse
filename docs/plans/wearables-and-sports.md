# Plan: any wearable, and tracking that fits the sport

Goal: Pulse is as useful to someone with a Garmin, Apple Watch, COROS, Oura or Ultrahuman as to someone with a WHOOP,
and every activity records what matters for that activity.

## Decisions

1. **Three routes for every brand, all local.** Apple Health (history, sleep, workouts), the standard Bluetooth heart
   rate service (live), and workout files (FIT, TCX, GPX) for what a brand keeps out of Apple Health.
   No vendor cloud APIs: they need a client secret or a partner contract, which a serverless open source app cannot
   hold safely, and they would send health data over the network.
2. **Brands are recognised, not special-cased.** `SourceKind` gains one case per brand, found from the bundle
   identifier of the app that wrote to Apple Health. It decides the name and the rank, nothing else.
   - An unknown raw value decodes as `.healthKit`, so an older Pulse can still read newer data from now on.
   - A saved order that lists `.healthKit` but not a new brand ranks that brand where `.healthKit` is, because
     that is where it was before.
   - A non-WHOOP Bluetooth sensor stays `.bluetoothHeartRate`.
3. **An activity is described by data.** `ActivityType` grows to about 40 cases. `ActivityProfile` says for each: group,
   whether it has a route, pace or speed or pace per 100 m or per 500 m, GPS limits, and which extra values can be entered.
   Unknown raw values decode as `.custom`. Existing raw values never change.
4. **Extra values** live in `Workout.details: [String: Double]?` with typed access through `WorkoutMetric`. Optional, inside
   the JSON payload, so there is no schema change and old payloads decode.
5. **Duplicate families** stay strings in the `family` column: "run" (outdoor, indoor, trail), "cycling" (outdoor, indoor,
   mountain), "swimming" (pool, open water), "snow" (ski, snowboard), otherwise the raw value.
6. **Old imports are upgraded without touching edits.** What the first version would have stored follows from the Apple Health
   type, so an import still equal to that was never edited. From now on `importedActivity` and `importedTitle` keep what
   the source said, so later choices, also a cleared title, are recognised. A re-read never replaces a value with nothing.
   After all ordinary types a separate pass reads workouts from the oldest stored import on. It only updates rows that
   still exist, attaches no routes, saves its cursor per page, and records when it is complete. It runs again after the user was
   asked for more Apple Health types.
7. **Snow sports.** One analysis for live, finish, trim and detail. Altitude is smoothed over time; highs and lows must be at least
   25 m apart. A descent is a run; stops and small rises do not split it. Between runs a rise is a lift; slower than
   1 m/s along the ground is a climb on foot. A rise across a signal gap still separates runs, but adds no distance, time or speed.
   Distance is downhill only, speed is over windows of 3 to 10 s with a plausible limit. `elevationGainMeters` stays nil.
   Stored points remember where a segment begins, so saving loses no breaks. `RouteTrack.Limits` keeps its saved form.
8. **Steps and cadence** for running, walking and hiking: a `CMPedometer` query over the active intervals at the end. Average cadence is
   steps by active time. Not available for workouts older than seven days, without permission, or on the simulator, and then left out.
   Treadmill distance is offered as an estimate and never replaces a typed one.
9. **Workout files.** Decoder in PulseServices without dependencies, from the public protocol. One transaction stores everything.
   A file that matches a workout Pulse already shows (same family, 70% overlap) completes that one: missing values, route,
   heart rate. Otherwise it becomes an import with source `file.<brand>`. An Apple Health copy that arrives later is hidden behind it,
   and a hidden copy hides nothing itself, as with tracked workouts. Heart rate is added once per source and interval.
   The importer is its own entry in Train, separate from restoring a backup, and "Open in Pulse" works from other apps.
10. **Existing sources are reclassified** from their stored bundle identifier at launch, which also covers a restored backup.
11. **Merged totals.** Steps and active energy are Apple Health's own merged totals. The sources screen says so and offers no order for them.

12. **A small Apple Watch app** (added after the review, on the owner's request). An Apple Watch does not broadcast heart rate, so
   without an app of its own it is the one popular watch that cannot show live heart rate in Pulse.
   - It runs the workout session on the watch and mirrors it to the iPhone with Apple's own API. No other background technique.
   - The watch saves the workout to Apple Health, as every watch app does. The iPhone stores its own record once and notes the
     identifier of the saved one, so it is neither exported again nor imported back.
   - A workout started on the watch without the iPhone nearby reaches Pulse through Apple Health like any other.
   - Swims are not offered: they need the water lock and lap detection.
   - A workout started on the watch is only shown on the iPhone while it runs. Recording it on both would leave two records of
     one workout that differ in every value.

## Plan review, 25 December 2026

Independent review by Codex. Accepted: 2 to 13, 15, 16, reflected above. Two in part:

- 1 (edits cannot be told from automatic values): the automatic value can be derived from the Apple Health type, so no guess and
  no question to the user is needed for old rows. Provenance is stored for new ones.
- 14 (route limits): the saved form does not change, so no migration. A test decodes a session saved by the first version.

## Steps

A. Core and store: source kinds, activities, profiles, details, families, upgrade rule. Tests.
B. Services: health mapping, second pass, snow analysis, route limits. Tests.
C. Workout file import (separate worktree). Tests with files built in code, and malformed input.
D. App: HealthKit types and sport quantities, extra access request, pedometer, start screen with groups and search,
   live layouts, details, editor fields, wearable guide, onboarding, sources screen.
E. Apple Watch app and the live provider on the iPhone.
F. Docs, full checks, independent review.

## Not in this change

Vendor cloud APIs, two Bluetooth heart rate sensors at once, Bluetooth power meters, foot pods and gym machines.
