# Implementation status

Working checklist. `[x]` built and covered by a check that ran, `[~]` built but not fully checked, `[ ]` open.

## Foundation
- [x] Domain model, time zones, source ranking
- [x] SQLite storage, migrations, invalidation, backup, restore, export, retention, deletion
- [x] Calculation engine and golden tests
- [x] Rollup pipeline, recalculation of changed days
- [x] Demo generator, separate database

## Data
- [~] Bluetooth heart rate sensors (simulated peripheral only, no hardware)
- [~] Apple Health import and workout export (fake source only, no device)
- [x] Manual sleep, corrections, naps
- [~] Morning HRV

## Screens
- [x] Onboarding
- [x] Today, customisation
- [x] Health, metric details, sleep, recovery, strain, energy, stress, heart rate
- [x] Sensor, troubleshooting, connection report, simulated sensor situations in the demo
- [x] Settings
- [ ] Train: cardio, strength, history, records
- [x] Journal, Trends, insights, reports

## System
- [~] Widgets
- [ ] Live Activity
- [~] App Intents
- [~] Notifications (planning tested, delivery not)
- [x] App lock

## Quality
- [ ] UI test flows
- [ ] Accessibility pass
- [ ] Performance pass
- [ ] Independent review and fixes
