# Implementation status

Working checklist. `[x]` built and covered by a check that ran, `[~]` built but not fully checked, `[ ]` open.

## Foundation
- [x] Domain model, time zones, source ranking
- [x] SQLite storage, migrations, invalidation, backup, restore, export, retention, deletion
- [x] Calculation engine and golden tests
- [x] Rollup pipeline, recalculation of changed days
- [x] Demo generator, separate database

## Data
- [~] Bluetooth heart rate sensors (simulated peripheral; a WHOOP 5.0 connects to an iPhone and sends heartbeat intervals, nothing else checked on hardware)
- [~] Apple Health import and workout export (fake source only, no device)
- [x] Manual sleep, corrections, naps
- [~] Morning HRV

## Screens
- [x] Onboarding
- [x] Today, customisation
- [x] Health, metric details, sleep, recovery, strain, energy, stress, heart rate
- [x] Sensor, troubleshooting, connection report, simulated sensor situations in the demo
- [x] Settings
- [x] Train: cardio, strength, templates, library, history, records, recovery after a relaunch (GPS simulated only)
- [x] Journal, Trends, insights, reports

## System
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
