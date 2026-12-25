# Privacy policy

In effect since 25 December 2026. It covers the Pulse app for iPhone and Apple Watch.

Pulse has no account, no server, no analytics and no advertising. The app contains no networking code of its
own. This page says what is stored, where, and who can see it.

## What is stored

| Data | Where | Protection |
| --- | --- | --- |
| Heart rate, heartbeat intervals, sleep, workouts, routes, journal, profile, scores | SQLite file in the app's private container | iOS data protection, readable after the first unlock following a restart |
| A few rounded numbers for widgets | Small file in the App Group, shared only with Pulse's own widget | Same |
| Preferences such as appearance and reminder times | `UserDefaults` | App container |
| Demo data | A separate database file | Same. Never mixed with yours |
| Exports and backups while you share them | Temporary folder, removed when the share sheet closes and again at every launch | Complete protection |

The database cannot use the strictest protection class, because recording has to continue while the iPhone is
locked. The optional app lock hides the app behind Face ID, Touch ID or the passcode. It protects the screen,
not the file; the file is protected by iOS.

## What leaves the iPhone

- **Nothing by itself.**
- Exports and backups that you share. They are not encrypted.
- Your own iPhone backups (iCloud or computer) include Pulse, as for any app.
- Links to this page and to the help page open in your browser, which then contacts GitHub.
- Opening a map of a route makes Apple Maps load map images for that area.
- Workouts you record, with their energy and distance, to Apple Health, only if you turn that on.
- Workouts you record with Pulse on an Apple Watch are saved to Apple Health, as by every workout app on the watch. During the
  workout your heart rate travels from the watch to your own iPhone over Apple's encrypted link. So does the time it ended.

## Permissions

| Permission | When it is asked | If you say no |
| --- | --- | --- |
| Bluetooth | When you first search for a sensor | No live sensor. Everything else works |
| Apple Health, reading | When you choose Apple Health | Use a sensor or enter values yourself. iOS never tells Pulse what you refused |
| Apple Health, writing workouts | Separately, when you turn on saving workouts | Workouts stay in Pulse |
| Location while using | When you start an outdoor workout with a route, on the iPhone or on the watch | The workout records without a map |
| Motion | When you finish a run, walk or hike | No steps or cadence. Distance on a treadmill is what you type |
| Apple Health on the watch | At the first workout on the watch | The watch app cannot record |
| Notifications | When you turn on a reminder | No reminders |
| Face ID | When you turn on the lock | Passcode |

## Workout files

Pulse reads the FIT, TCX and GPX files you choose or open in it. Files handed over by another app are copied by iOS into Pulse's
inbox and deleted after reading. Names, serial numbers and account details in them are not stored.

## On screen

Widgets on the Lock Screen and notifications show no health values unless you turn that on. A running workout then
shows its kind and the time, without distance, exercises or the name you gave it, and the alert after a rest names
neither exercise nor load. The app switcher
shows a cover while the lock is on. Siri answers questions about your scores only when the iPhone is unlocked.

## Logs

Ordinary logs contain counts and states, never health values, names or identifiers. The connection report that
you can share for support describes the Bluetooth link and leaves out heart rate values, device names and
identifiers. You see the full text before you share it.

## Deleting

Settings, Delete all data, removes every record, clears preferences and widget data, and overwrites the freed
database pages. The demo is removed too. If the app is closed in the middle, the next launch completes it. Apple Health and files you exported are not touched. Deleting the app removes everything too.

Shortening a recorded workout removes the positions outside its new times. That is how you cut your front door out
of a route. Forgetting a sensor can also delete everything it recorded.

## Questions and changes

Ask in an [issue](https://github.com/manoloenriquez/pulse/issues). Issues are public, so leave out health data. Changes to this page are
listed in its [history](https://github.com/manoloenriquez/pulse/commits/main/docs/PRIVACY.md).

## For developers

The privacy manifests of the app, the widget and the watch app declare no tracking and no collected data. Do not add analytics, crash reporters
or remote configuration. Do not log values that come from a sensor, Apple Health, the journal or the profile.
