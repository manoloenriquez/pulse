# Pulse

Local-first iOS 18+ health and training app. Swift 6, SwiftUI, GRDB. No backend, no account, MIT licence.

## Layout

```
Pulse/            app target: App/ (launch, object graph, routing), DesignSystem/, Features/, Platform/ (iOS-only adapters), Intents/
Widgets/          widget extension and Live Activity
Shared/           compiled into the app and the extension
Watch/            Apple Watch app: one workout session, no database
WatchShared/      compiled into the app and the watch app: messages, activity mapping
Packages/
  PulseCore       domain types, time, no dependencies
  PulseMetrics    pure calculations
  PulseStore      SQLite, migrations, backup, export
  PulseDevices    Bluetooth, parser, state machine, simulator
  PulseServices   orchestration: rollups, recording, Apple Health sync, workouts, demo
PulseTests/  PulseUITests/  PulseWatchUITests/
```

Read first: `docs/ARCHITECTURE.md` (decisions and contracts), `docs/IMPLEMENTATION_STATUS.md` (what is done),
`docs/KNOWN_LIMITATIONS.md`. Before touching a screen: `docs/CONTRIBUTING_UI.md`.

## Commands

```bash
xcodegen generate                              # after adding, moving or removing files; commit the project
(cd Packages/PulseMetrics && swift test)       # any package, runs on macOS in seconds
xcodebuild -project Pulse.xcodeproj -scheme Pulse -destination 'platform=iOS Simulator,name=iPhone 18 Pro' build
xcodebuild ... test                            # app and UI tests
xcodebuild ... -scheme "Pulse Watch" -destination 'platform=watchOS Simulator,name=Apple Watch Series 12 (46mm)' test
```

Start with the demo: scheme `Pulse Demo`, or launch argument `-demo`. Debug builds also accept `-uiTesting`
(own storage), `-resetState`, `-appearance dark|light`, `-open pulse://metric/recovery`, `-sensor <scenario>` and the
workout states listed in `TrainStage.swift`.

## TestFlight

- TestFlight: `asc workflow run check` (unsigned archive, safe) · `asc workflow run testflight` (**uploads**; ask the owner first). Details: `README.md`.

## Environment

No environment variables and no secrets. Signing lives in `Config/Local.xcconfig` (ignored by git), copied from
`Config/Local.example.xcconfig`. The simulator needs none of it.

## Rules

- `project.yml` is the source of the Xcode project. Never edit `project.pbxproj` by hand.
- Packages stay free of UIKit, SwiftUI, HealthKit and CoreLocation, so that they test on macOS.
- The app target is MainActor by default; packages are nonisolated.
- Dates: use `TimeZoneTimeline` and `LocalDay`. Never derive a day from `Date()` and the current calendar.
- Missing data is `Derived.unavailable` with a reason, never zero.
- Sources are ranked, never averaged or added. RMSSD and SDNN never mix.
- Formula change: tests, `docs/ALGORITHMS.md` and the algorithm version move together.
- Schema change: a new migration, never an edit to a released one.
- Demo data lives in its own database and object graph, and has no route to Apple Health.
- Wearables: Apple Health, the standard Bluetooth service and workout files. No vendor clouds, no code for one brand.
- A new sport is a case in `ActivityType` with its `ActivityProfile`. Raw values never change.
- HealthKit cannot mirror a workout between simulators. Test the watch link with the fake in `PulseTests/WatchLinkTests`.
- WHOOP: the standard Heart Rate Service only. No proprietary protocol, certificates or firmware changes.
- No health values in logs. No network requests. No new dependencies without a strong reason.
- Never mark hardware behaviour as verified from a simulator.
