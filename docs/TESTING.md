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
| Hardware | [PHYSICAL_DEVICE_TESTING.md](PHYSICAL_DEVICE_TESTING.md) | Your iPhone | Everything a simulator cannot show |

## Run

```bash
for p in PulseCore PulseMetrics PulseStore PulseDevices PulseServices; do (cd Packages/$p && swift test) || break; done

xcodebuild -project Pulse.xcodeproj -scheme Pulse \
  -destination 'platform=iOS Simulator,name=iPhone 18 Pro' test
```

One suite: add `-only-testing:PulseTests/RoutingTests`.

## Screenshots

`ScreenshotTour` walks through the app with demo data. Without configuration the images are attached to the test
results. To write files, name a folder:

```bash
TEST_RUNNER_SCREENSHOTS=/tmp/pulse TEST_RUNNER_APPEARANCE=light \
  xcodebuild ... test -only-testing:PulseUITests/ScreenshotTour
```

`TEST_RUNNER_TEXT_SIZE=UICTContentSizeCategoryAccessibilityL` sets a larger text size.

## Rules

- Use Swift Testing for logic and XCTest only for UI automation.
- Pass the clock in. Tests never depend on today's date.
- Use an in-memory database, or a temporary folder that the test removes.
- UI tests launch with `-uiTesting`, which gives them their own preferences and files.
- The simulator has no Bluetooth, no background relaunch by a sensor, no real location and no paired watch.
  A passing test there says nothing about hardware.
