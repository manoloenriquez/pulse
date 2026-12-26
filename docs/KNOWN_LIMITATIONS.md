# Known limitations

## Not verified on hardware

This version has only had a first check on one iPhone: a WHOOP 5.0 connects and sends heartbeat intervals, and
Apple Health connects. Accuracy, overnight recording, range and battery use are not tested. The Bluetooth
code is tested against a simulated peripheral that sends real packet bytes, and Apple Health sync against a fake
source. The Apple Watch app runs in the simulator, but its live link to the iPhone has never run on real devices.
Ski runs, step counts and imported files were tested with generated recordings only. Work through [PHYSICAL_DEVICE_TESTING.md](PHYSICAL_DEVICE_TESTING.md) before relying on it.

## Sensors

- **WHOOP stored recordings are not read.** Pulse receives only what the band broadcasts live. Time out of range,
  with the app force quit, or with Bluetooth off is a gap. Skin temperature, SpO2, respiratory rate and steps from
  the band are not available this way.
- A WHOOP firmware update may stop the broadcast. One public report describes that for 50.44.1.0.
- One sensor records at a time.
- One lost heart rate notification looks the same as a late one, so two beats that are one apart can count as
  neighbours. A test with one lost beat every five minutes changes a night's HRV by less than one percent.
- What a brand shares with Apple Health is its own decision and changes without notice. If your wearable shares no HRV, recovery
  rests on resting heart rate and sleep.
- A Garmin watch probably sends heart rate without heartbeat intervals, so it gives no HRV over Bluetooth.
- After a force quit iOS does not restart an app for Bluetooth. You have to open Pulse again.

## Calculations

- Scores are Pulse's own. They will differ from WHOOP, Garmin and Apple.
- The weights in recovery, energy and stress are reasoned choices, not clinically validated. See
  [ALGORITHMS.md](ALGORITHMS.md).
- Recovery needs seven usable nights. Before that there is none.
- A new day begins with the night's sleep, so it appears only when the sleep has reached Pulse. Without any, the old day ends three
  hours before your usual wake time. If you are still awake then, what you do counts for the new day until the sleep arrives.
- A night in two parts begins with the first, but its duration and score come from the longer part.
- When nothing else recorded a night, Pulse estimates it from calm heart rate. That needs a sensor that records all night, from
  before falling asleep until after waking. It has no stages, counts lying still as sleep, and has only been checked with simulated
  nights. If part of the night is missing, Pulse only suggests times and you confirm them. Naps are never estimated.
- Without any other source, the new day appears about half an hour after waking, or as soon as you open Pulse.
- Without a measured maximum heart rate, zones rest on an age formula that is often off by ten beats.
- Calories come only from Apple Health.
- With limited storage of detailed readings, an old day that is calculated again, for example after a profile change,
  gets its stress from heart rate alone.
- Habit insights show what tends to occur together. They cannot show causes.

## Workouts

- Swimming can be logged afterwards, imported from Apple Health or read from a file. Pulse has no way to count laps.
- On a treadmill Pulse offers an estimate from the iPhone's motion sensor. It counts only if you accept it.
- For workouts recorded on the iPhone, distance and pace come from its GPS, also when a watch or band adds heart rate.
- Ski runs and lifts are found from altitude. A descent of less than 25 m is not a run, a long flat traverse can be too slow to
  count as moving, and a gondola without GPS reception leaves out what happened inside.
- Steps and cadence need the iPhone on your body, and are available for the last seven days only.
- Power is read from files and from Apple Health. Pulse does not connect to power meters or cadence sensors.
- Workout files hold up to 64 MB, a ZIP up to 20 workouts. ZIP files are chosen in Train; other apps can hand over FIT, TCX and
  GPX directly. Calories in files are left out, because most include what your body uses at rest.
- A workout in a file can last up to 48 hours. Single points with a date far from the rest are ignored; a file in which no part is
  clearly the workout is refused. In a ZIP, broken files are counted and skipped.
- The exercise library has no videos.
- When two apps report the same workout, Pulse shows the longer record. It recognises them only if both name the same
  kind of activity.

## Apple Watch

- Workouts only. No recovery, sleep or complications on the watch, and no swims.
- A workout started on the watch reaches the iPhone through Apple Health when it is finished, so its detail in Pulse is what
  Apple Health keeps.
- A workout is matched with the one on the iPhone only if both are of the same kind for Apple Health.
- As long as the watch has not reported that it saved, Pulse on the iPhone does not write its own copy to Apple Health.
- If a shared workout ends on the iPhone while the watch is out of reach, the watch keeps running until it is back. It then ends at
  the time the iPhone recorded. After three days without contact it has to be ended on the watch.
- If it ends on the watch while the iPhone is out of reach, the workout on the iPhone goes on until iOS delivers the message, then
  ends at the right time.
- A second workout started within seconds of the last one reaches the watch only after it has finished saving.

## Apple Health

- On iOS 27 you also choose how far back an app may read. With "Past 30 Days" older history never reaches Pulse.
- iOS never reveals that reading was refused. Pulse can only say that nothing readable was found.
- The first import covers 400 days, and 90 days of detailed heart rate.
- Routes that another app attaches to a workout later, without changing the workout, are not picked up.
- Background updates arrive when iOS allows, not on a schedule.
- What you change or delete in Pulse stays in Pulse. A workout already saved to Apple Health is not changed or removed
  there; delete it in the Health app.

## App

- iPhone in portrait only. There is no iPad layout.
- English only.
- Backups are not encrypted.
- No synchronisation between devices. Move data with a backup.
- Notifications are planned from the data known when Pulse last ran.
