# Physical device testing

A checklist for one iPhone, a WHOOP 5.0 and a Garmin Forerunner 965, with extra parts for an Apple Watch, skiing and files. The simulator has no Bluetooth, so
everything here is unproven until you run it. Allow about an hour for parts 1 to 5. The overnight, battery
and Apple Health tests need separate sessions.

After each test, open the connection report in Pulse and note its counts. The report contains no names,
identifiers or heart rate values.

## Before you start

- [ ] Install Pulse on the iPhone and turn off demo mode.
- [ ] Note the versions: iPhone model ______ iOS ______ Pulse build ______
- [ ] WHOOP firmware, shown in Pulse after connecting: ______
- [ ] Forerunner 965 software version: ______
- [ ] Decide what to do about WHOOP updates. The WHOOP app can update the band without asking, and a new
      firmware may behave differently. Write down the version before every test.
- [ ] Charge the band above 60%.

## 1. First connection to the WHOOP

1. Before opening the Devices screen, check that iOS has not asked for Bluetooth permission yet.
2. Close the WHOOP app. Wear the band.
3. In Pulse, add a sensor. iOS asks for permission now. Allow it.
4. The band should appear within 15 seconds. Connect.

- [ ] 1a. Permission is requested only after you ask to add a sensor.
- [ ] 1b. The band appears and is labeled WHOOP.
- [ ] 1c. The first reading arrives within 15 seconds.
- [ ] 1d. Did iOS ask to pair? Expected: no. Note yes or no.
- [ ] 1e. Is a battery level shown? Note yes or no.

If it connects but stays silent, note the message, then turn on heart rate broadcast in the WHOOP app if it
offers that, and try again. **Record which of the two worked.** Public reports leave this question open.

## 2. Heart rate and R-R intervals

1. Sit still for 5 minutes with the band on.
2. Compare the heart rate with the Forerunner 965 three times, one minute apart.
3. Check in Devices that heartbeat intervals are listed as available.

- [ ] 2a. The heart rate is within about 5 bpm of the watch at rest.
- [ ] 2b. Heartbeat intervals are received.
- [ ] 2c. In the report, "Recording breaks" is low: no more than one per minute at rest. If it is higher,
      note which reason dominates. Many `missingBeats` breaks may mean that the band delivers intervals
      late or in batches, and that the 2.5-second tolerance in `RRAssembler` needs to change.
- [ ] 2d. Take the band off for one minute, then put it back on. Pulse shows that readings stopped, resumes
      by itself, and records a gap.

## 3. Range and interruptions

- [ ] 3a. Leave the iPhone and walk away until Pulse loses the band. Stay away for 5 minutes and return.
      It reconnects without a tap. Time until the first reading: ______
- [ ] 3b. Repeat with the iPhone locked.
- [ ] 3c. Turn Bluetooth off in Settings, wait one minute, turn it on. Pulse reconnects by itself while it
      is still open.
- [ ] 3d. Turn Airplane Mode on and off. Same expectation.
- [ ] 3e. Disconnect in Pulse. Wait 5 minutes and walk out of range and back. It must **not** reconnect.
- [ ] 3f. Connect again by hand. The gap is labeled as your own disconnect.

## 4. The WHOOP app at the same time

- [ ] 4a. With Pulse receiving, open the WHOOP app. Does Pulse keep receiving? ______
- [ ] 4b. Force quit the WHOOP app. Does Pulse recover, and how quickly? ______
- [ ] 4c. Start with the WHOOP app already connected, then scan in Pulse. The band should be listed as
      already connected to this iPhone.
- [ ] 4d. Check the firmware version again. Did it change? ______

## 5. App and phone states

Keep the band on, with Pulse receiving at the start of each test.

- [ ] 5a. **Screen locked, 30 minutes.** There is no gap in the heart rate chart.
- [ ] 5b. **Other apps, 30 minutes.** Use the camera and a game, so that iOS may remove Pulse from memory.
      Recording continues, or resumes with a gap labeled as the app not running.
- [ ] 5c. **Force quit.** Swipe Pulse away and wait 10 minutes. Recording is expected to **stop**. This is
      an iOS rule. Open Pulse: it reconnects and shows the gap.
- [ ] 5d. **Restart.** Restart the iPhone and leave it locked for 5 minutes. Then unlock it, but do not open
      Pulse for 10 minutes. Afterwards, open Pulse and note when recording resumed: ______
- [ ] 5e. **Low Power Mode, 30 minutes, locked.** There is no gap.

## 6. Overnight

Do this on at least three nights. Do not force quit Pulse before going to sleep.

1. Note the battery of the iPhone and the band at bedtime and on waking.
2. Keep the iPhone within 3 meters, locked and face down.
3. In the morning, export the connection report before doing anything else.

- [ ] 6a. Recorded time is at least 95% of the time in bed.
- [ ] 6b. The longest gap is shorter than 5 minutes.
- [ ] 6c. Overnight HRV is calculated and marked as measured from intervals.
- [ ] 6d. Heart rate at a few points agrees with the Forerunner 965, if you wore it too.
- [ ] 6e. After midnight and before sleep, Today and the widgets still show the evening's scores. A workout then adds to its strain.
- [ ] 6f. After waking, once the sleep has arrived, Today shows the new day, and the workout is still on the day before.
- [ ] 6g. On a night that no other app shares with Apple Health, Sleep shows an estimated night after waking. Its times: ______ Yours: ______
- [ ] 6h. If another source shares the same night later, it replaces the estimate.

| Night | Hours in bed | Hours recorded | Gaps | Longest gap | Links ended | Breaks per hour | iPhone battery used | Band battery used |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | | | | | | | | |
| 2 | | | | | | | | |
| 3 | | | | | | | | |

## 7. Battery

One night proves little, because iPhone battery use varies. Compare like with like.

1. Pick six nights. Alternate: Pulse connected, Pulse disconnected (use Disconnect in Pulse).
2. Before each night: charge the iPhone to between 80 and 90%, unplug it, restart it, unlock it once, open
   Pulse, then lock the phone.
3. Keep Wi-Fi, Focus, Low Power Mode and the phone's position the same on all six nights.
4. Note the iPhone and band percentages when you lock the phone, and 7 to 9 hours later.
5. Work out percent per hour for each night. Compare the averages of the two groups.
6. Also note Pulse's share in Settings, Battery.

- [ ] 7a. iPhone: extra use with Pulse connected: ______ % per hour. Goal: 1 or less.
- [ ] 7b. Band: extra use with Pulse connected: ______ % per hour.

| Night | Pulse | iPhone start | iPhone end | Band start | Band end | Hours | iPhone % per hour | Band % per hour |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| 1 | Connected | | | | | | | |
| 2 | Off | | | | | | | |
| 3 | Connected | | | | | | | |
| 4 | Off | | | | | | | |
| 5 | Connected | | | | | | | |
| 6 | Off | | | | | | | |

## 8. Forerunner 965 over Bluetooth

1. On the watch: Health & Wellness, Wrist Heart Rate, Broadcast Heart Rate, then START.
2. Add it as a sensor in Pulse.

- [ ] 8a. The watch appears and connects. Name shown: ______
- [ ] 8b. Heart rate arrives.
- [ ] 8c. Are heartbeat intervals received? Expected: probably not. Note yes or no.
- [ ] 8d. If not, Pulse says that this sensor cannot provide heart rate variability.
- [ ] 8e. Switch between the band and the watch. Each keeps its own history.
- [ ] 8f. Stop broadcasting. Pulse shows that it is out of reach and does not show an old heart rate as current.

## 9. Garmin through Apple Health

1. In Garmin Connect, allow all categories for Apple Health. In Pulse, allow reading them.
2. Record a short activity on the watch. Sync, with Garmin Connect open on screen.

- [ ] 9a. The activity appears in Apple Health. After how long? ______
- [ ] 9b. It appears in Pulse. After how long, without opening Pulse? ______
- [ ] 9c. Steps in Pulse match the Health app for the same day, not the sum of iPhone and watch.
- [ ] 9d. Which types arrived? Heart rate __ Resting heart rate __ Steps __ Energy __ Distance __
      Sleep __ Sleep stages __ Workouts __ HRV __
- [ ] 9e. Delete the activity in the Health app. It disappears from Pulse.

## 10. GPS workout

Walk or run outside for at least 20 minutes, with the band connected and the Forerunner 965 recording the
same activity.

- [ ] 10a. Lock the phone within the first minute. The route has no straight lines across missing parts.
- [ ] 10b. Distance is within 3% of the watch. Pulse ______ Watch ______
- [ ] 10c. Heart rate is recorded throughout. Gaps: ______
- [ ] 10d. Take a call and use another app. The workout continues.
- [ ] 10e. After you finish, the location indicator disappears.
- [ ] 10f. iPhone battery used: ______ %

## 11. Apple Watch

Needs an Apple Watch with watchOS 11 or later, paired with the iPhone. Nothing here can be checked in a simulator.

1. Install Pulse on the watch (Watch app, Available Apps). Start and finish one short workout on the watch to give permission.
2. Connect Apple Health in Pulse on the iPhone.

- [ ] 11a. Start a run on the iPhone. Pulse opens on the watch. After how long? ______
- [ ] 11b. Heart rate from the watch appears on the iPhone. Delay behind the watch: ______
- [ ] 11c. Pause and continue on the iPhone, then on the watch. Both sides agree each time.
- [ ] 11d. Finish on the iPhone. The watch stops. Apple Health holds **one** workout, Pulse shows **one**.
- [ ] 11e. Repeat and finish on the watch. The workout is stored on the iPhone without a tap.
- [ ] 11f. Discard on the iPhone. Nothing reaches Apple Health.
- [ ] 11g. Start on the watch with the iPhone in another room, then come back. The Train screen shows the workout. It appears in
      Pulse after it is finished: ______ minutes.
- [ ] 11h. Walk out of range for five minutes during a shared workout. Heart rate returns by itself, and the workout is stored once.
- [ ] 11i. Force quit Pulse on the iPhone during a shared workout, then open it. Both continue.
- [ ] 11j. Connect a chest strap during a shared workout. Pulse shows the strap.
- [ ] 11k. Outdoors with the wrist down for ten minutes, the workout in the Fitness app has a route without gaps.
- [ ] 11l. Finish on the iPhone and start another workout within five seconds. The watch joins the new one, and both are stored once.
- [ ] 11m. Turn the watch to Airplane Mode during a shared workout, finish on the iPhone, then turn it off again. The watch ends too.
- [ ] 11n. Watch battery used in one hour: ______ %

## 12. Skiing, steps and files

- [ ] 12a. A ski day of at least five runs. Runs counted ______ really skied ______. Descent within 10% of another app.
- [ ] 12b. Lifts are not counted as distance or speed. Top speed is believable.
- [ ] 12c. iPhone battery used by the day: ______ %
- [ ] 12d. A run with the iPhone in a pocket. Steps within 5% of the watch.
- [ ] 12e. Export the original file of a Garmin activity and open it in Pulse. Time, distance, heart rate and route match.
- [ ] 12f. Do the same for an activity that is already in Pulse from Apple Health. It is completed, not doubled.

## Results

Use Pass, Fail or Skipped. Write "Fail" when unsure, and say what you saw.

| Date | Test | Device and firmware | iOS | Result | Notes |
| --- | --- | --- | --- | --- | --- |
| 2026-12-25 | 1. First connection | WHOOP 5.0, firmware not noted | 27.3.1 | Partly | The band connects. 1a, 1c, 1d and 1e not noted, nor whether the WHOOP app's broadcast setting was needed |
| 2026-12-25 | 2. Heart rate and R-R | WHOOP 5.0, firmware not noted | 27.3.1 | Partly | 2b passed: heartbeat intervals are listed. Not compared with the watch |
| | 3. Range and interruptions | | | | |
| | 4. WHOOP app | | | | |
| | 5a. Screen locked | | | | |
| | 5b. Other apps | | | | |
| | 5c. Force quit | | | | |
| | 5d. Restart | | | | |
| | 5e. Low Power Mode | | | | |
| | 6. Overnight | | | | |
| | 7. Battery | | | | |
| | 8. Forerunner 965 over Bluetooth | | | | |
| | 9. Garmin through Apple Health | | | | |
| | 10. GPS workout | | | | |
| | 11. Apple Watch | | | | |
| | 12. Skiing, steps and files | | | | |

When a test passes, update the status in [DEVICE_COMPATIBILITY.md](DEVICE_COMPATIBILITY.md) with the date
and the firmware version. A result applies to that firmware only.
