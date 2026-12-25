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
6. **Old imports are upgraded.** Skiing, tennis, rowing and so on were stored as `.custom` or `.cardio`. After the normal
   workout sync (own anchor, so deletions are not lost) a second pass with its own checkpoint reads all workouts once more.
   `saveImported` keeps the user's edits, except that `.custom` becomes the specific activity, `.cardio` becomes
   rowing, elliptical, stairs or functional training, and an automatic title is dropped.
   The pass is repeated after the user grants more Apple Health types.
7. **Snow sports.** Runs come from altitude: smoothed, then alternating highs and lows at least 25 m apart. A descent is a run; stops
   and small rises do not split it. A climb is a lift, or a climb on foot when slower than 1.2 m/s. Distance is downhill
   distance only; lift time, vertical, runs and top speed (best over about 5 s) are kept in `details`. `elevationGainMeters` is nil.
8. **Steps and cadence** for running, walking and hiking come from the iPhone's pedometer at the end of the workout (`CMPedometer`
   query over the active intervals). Treadmill distance is prefilled from it and marked as an estimate.
9. **Workout files.** Decoder in PulseServices without dependencies, written from the public protocol. A file import has origin
   `.imported`, source `file.<brand>`, a deterministic ID from the contents, and its heart rate is stored with origin
   `.fileImport`. Among imports of the same workout a file wins over Apple Health, because it is the original.

## Steps

A. Core and store: source kinds, activities, profiles, details, families, upgrade rule. Tests.
B. Services: health mapping, second pass, snow analysis, route limits. Tests.
C. Workout file import (separate worktree). Tests with files built in code, and malformed input.
D. App: HealthKit types and sport quantities, extra access request, pedometer, start screen with groups and search,
   live layouts, details, editor fields, wearable guide, onboarding, sources screen.
E. Docs, full checks, independent review.

## Not in this change

Vendor cloud APIs, an Apple Watch app, two Bluetooth heart rate sensors at once, Bluetooth power meters, foot pods and gym machines.
