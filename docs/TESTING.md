# Testing

## Layers

| Layer | Where | Runs on | Covers |
| --- | --- | --- | --- |
| Domain and time | `Packages/PulseCore` | macOS | Days, time zones, daylight saving, source ranking |
| Calculations | `Packages/PulseMetrics` | macOS | HRV, recovery, strain, sleep, insights, coaching, golden values, speed |
| Storage | `Packages/PulseStore` | macOS | Migrations, imports, deletions, invalidation, backup, restore, export |
| Bluetooth | `Packages/PulseDevices` | macOS | Parser with published packets, state machine, reconnection, gaps, simulator |
| Orchestration | `Packages/PulseServices` | macOS | Rollups, recording, Apple Health sync with a fake source, workouts, demo pipeline |
| App logic | `PulseTests` | Simulator | Routing, preferences, history, formatting, separation of demo and own data |
| Whole app | `PulseUITests` | Simulator | Onboarding, navigation, workouts, journal, settings, relaunch, screenshots |
| Watch app | `PulseWatchUITests` | Watch simulator | Start, live values, pause, finish, saving to Apple Health |
| Hardware | [PHYSICAL_DEVICE_TESTING.md](PHYSICAL_DEVICE_TESTING.md) | Your iPhone | Everything a simulator cannot show |

## Run

```bash
for p in PulseCore PulseMetrics PulseStore PulseDevices PulseServices; do (cd Packages/$p && swift test) || break; done

xcodebuild -project Pulse.xcodeproj -scheme Pulse \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
```

One suite: add `-only-testing:PulseTests/RoutingTests`.

The watch app has its own scheme. The first run answers the permission questions by itself:

```bash
xcodebuild -project Pulse.xcodeproj -scheme "Pulse Watch" \
  -destination 'platform=watchOS Simulator,name=Apple Watch Series 12 (46mm)' test
```

HealthKit cannot mirror a workout between simulators ("Remote device is unreachable"). `PulseTests/WatchLinkTests` therefore
plays the watch. `PulseUITests/WatchLinkTests` checks the real link and is skipped unless `TEST_RUNNER_WATCH=1` is set; run it on an
iPhone with a paired watch.

## Screenshots

`ScreenshotTour` walks through the app with demo data. Without configuration the images are attached to the test
results. To write files, name a folder:

```bash
TEST_RUNNER_SCREENSHOTS=/tmp/pulse TEST_RUNNER_APPEARANCE=light \
  xcodebuild ... test -only-testing:PulseUITests/ScreenshotTour
```

`TEST_RUNNER_TEXT_SIZE=UICTContentSizeCategoryAccessibilityL` sets a larger text size.

`WidgetTour` photographs the widgets in the system's widget gallery.

## App lock

`LockTour` turns the lock on, leaves and returns with a sheet open, relaunches, and checks that nothing behind the
cover can be seen or read by VoiceOver. It is skipped unless `TEST_RUNNER_FACE_ID=1` is set. Enrol Face ID on the
simulator first (Features > Face ID > Enrolled) and choose *Matching Face* whenever the prompt appears, or send it:

```sh
xcrun simctl spawn booted notifyutil -s com.apple.BiometricKit.enrollmentChanged 1
xcrun simctl spawn booted notifyutil -p com.apple.BiometricKit.enrollmentChanged
xcrun simctl spawn booted notifyutil -p com.apple.BiometricKit_Sim.pearl.match
```

## Performance

Measured on 2026-12-25 with a Release build, four months of demo data, iPhone 18 Pro Max simulator on a busy Mac.
Simulator numbers show that nothing is badly wrong. They do not predict an iPhone.

| What | Result |
| --- | --- |
| First demo start: generate 120 days, calculate every score | about 7 s, once, with progress shown |
| Later starts: opening, checking and reading the database | about 0.1 s |
| Today on screen, sensor sending every second | 0 to 3% CPU |
| Memory footprint | 44 MB, peak 45 MB |
| One year of minute heart rate for a chart, 200,000 samples (test `yearChart`) | limit 850 ms |

`PerformanceTests` repeats the launch, scrolling and idle measurements. On an iPhone, use the Time Profiler, Hangs and
Energy templates in Instruments. Battery use needs the overnight comparison in
[PHYSICAL_DEVICE_TESTING.md](PHYSICAL_DEVICE_TESTING.md#7-battery).

## Rules

- Use Swift Testing for logic and XCTest only for UI automation.
- Pass the clock in. Tests never depend on today's date.
- Use an in-memory database, or a temporary folder that the test removes.
- UI tests launch with `-uiTesting`, which gives them their own preferences and files.
- The simulator has no Bluetooth, no background relaunch by a sensor, no real location and no link to a watch.
  A passing test there says nothing about hardware.
