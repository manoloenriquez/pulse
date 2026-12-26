# Implementation status

Working checklist. `[x]` built and covered by a check that ran, `[~]` built but not fully checked, `[ ]` open.

## Foundation
- [x] Domain model, time zones, source ranking
- [x] SQLite storage, migrations, invalidation, backup, restore, export, retention, deletion
- [x] Calculation engine and golden tests
- [x] Rollup pipeline, recalculation of changed days
- [x] Days that begin with sleep instead of at midnight (simulator only, no night on an iPhone yet)
- [x] Demo generator, separate database

## Data
- [~] Bluetooth heart rate sensors (simulated peripheral; a WHOOP 5.0 connects to an iPhone and sends heartbeat intervals, nothing else checked on hardware)
- [~] Apple Health import and workout export (fake source only, no device)
- [~] Wearable brands from Apple Health, with names and ranks (bundle identifiers from the App Store catalogue; no brand's data seen yet besides the owner's)
- [~] Workout files: FIT, TCX, GPX, ZIP (generated recordings only, no file from a real device)
- [x] Manual sleep, corrections, naps
- [~] Nights estimated from heart rate when nothing else recorded them (simulated nights only)
- [~] Morning HRV

## Screens
- [x] Onboarding
- [x] Today, customisation
- [x] Health, metric details, sleep, recovery, strain, energy, stress, heart rate
- [x] Sensor, troubleshooting, connection report, simulated sensor situations in the demo
- [x] Settings
- [x] Train: cardio, strength, templates, library, history, records, recovery after a relaunch (GPS simulated only)
- [~] 43 activities with their own data; ski runs and lifts from altitude (generated days only)
- [x] Guide for connecting each wearable
- [x] Journal, Trends, insights, reports

## System
- [~] Apple Watch app: start, live values, pause, finish, saved to Apple Health (simulator with simulated heart rate)
- [~] Watch and iPhone sharing one workout (iPhone side tested with a fake watch; the real link has never run)
- [~] Widgets (Home Screen gallery seen in the simulator; Lock Screen not)
- [~] Live Activity (seen in the simulator, not on an iPhone)
- [~] App Intents
- [~] Notifications (planning tested, delivery not)
- [x] App lock (simulated Face ID)

## Quality
- [x] UI test flows: onboarding, navigation, links, details, workouts, strength, journal, settings, sensor problems, deletion
- [~] Accessibility: automated audit, largest text sizes, light and dark, Reduce Motion in code. No session with VoiceOver on an iPhone
- [~] Performance: launch, scrolling, idle CPU and memory in the simulator. No battery measurement
- [x] Independent review by a second model, two rounds. First: 24 distinct findings, 23 fixed, 1 answered with a measurement
  (a single lost beat notification, see KNOWN_LIMITATIONS.md). Second: 20 findings, all fixed. The fixes of the second
  round are covered by tests but were not reviewed again
- [x] Independent review of wearables, sports and the watch app, two rounds by fresh reviewers. First: 22 findings, all fixed. Second: 10
  findings, all fixed. The last fixes are covered by tests but were not reviewed again
- [x] Independent review of days that begin with sleep, two rounds by a second model. First: 11 findings, 10 fixed, 1 rejected (sleep records
  from the future). Second: 6 findings, 5 fixed, 1 rejected (arriving in a time zone during its repeated hour). The last fixes are
  covered by tests, except the two for the clock of an open app and the chart, and were not reviewed again
