# Device compatibility

Sources last checked: 25 December 2026.

**Almost nothing on this page has been verified on hardware by this project yet.** The one exception so far is a
first connection to a WHOOP 5.0. The tables say where each statement comes from. Use [PHYSICAL_DEVICE_TESTING.md](PHYSICAL_DEVICE_TESTING.md) to check your own
devices, then update the status here.

| Status | Meaning |
| --- | --- |
| First check | Seen once on a real device by the owner. No accuracy, overnight or range test yet. |
| Documented | The maker or Apple says so. Not tested by us. |
| Reported by others | Users of other software observed it. Not tested by us. |
| Not tested | We expect it from the standard, but have no direct evidence. |
| Unknown | No reliable source found, or sources disagree. |

## Three ways in

Every brand reaches Pulse by one or more of these. All of them work on the iPhone alone, without a vendor account.

| Way | Brings | Works with |
| --- | --- | --- |
| Apple Health | Sleep, resting heart rate, HRV, steps, workouts, as far as the brand shares them | Any app that writes to Apple Health |
| Bluetooth Heart Rate Service | Live heart rate, often heartbeat intervals | Chest straps, WHOOP, watches in broadcast mode |
| Workout files (FIT, TCX, GPX) | One workout in detail: route, heart rate, power, cadence | Brands that let you export an activity |

An Apple Watch has a fourth: the Pulse app on the watch.

Pulse recognises these brands by the app that wrote to Apple Health: Garmin, WHOOP, Oura, Ultrahuman, COROS, Polar, Suunto,
Fitbit, Withings, Amazfit, Samsung, Xiaomi, Huawei, RingConn, Circular and Wahoo. Everything else appears under its own name
as "Apple Health". The brand decides the name and the default rank of a source, nothing else. You can change the order under
Settings, Data sources. Two wearables can be used at the same time: Pulse picks one per moment and never adds them up.

**None of the brands' cloud interfaces are used.** Oura, WHOOP and Ultrahuman offer them with a client secret, Garmin, COROS and
Suunto only to approved partners [12]. An app without a server cannot keep a secret, and the data would leave the iPhone.

## Matrix

| Device | Route into Pulse | Heart rate | R-R intervals | Battery | Stored history | Status |
| --- | --- | --- | --- | --- | --- | --- |
| WHOOP 5.0, firmware 50.43.2.0 | Bluetooth Heart Rate Service | Yes [1][2] | Yes [1][2] | Unknown over the standard service | No | First check, 25 December 2026: connects, and Pulse received heartbeat intervals. Firmware still to be confirmed. The rest is reported by others |
| WHOOP MG, firmware 50.44.1.0 | Bluetooth Heart Rate Service | One report of no packets at all [1] | Same report | Unknown | No | Reported by others |
| Garmin Forerunner 965, broadcasting | Bluetooth Heart Rate Service | Yes, after turning on Broadcast Heart Rate [4][5] | Probably not. Garmin does not mention it, and users of other models report none [6][7] | Not tested | No | Heart rate documented. R-R not tested |
| Garmin Forerunner 965, synced | Garmin Connect, then Apple Health | Partly [8] | No source found | No | What Garmin Connect shares | Documented in part |
| Polar H10 | Bluetooth Heart Rate Service | Yes [9] | Yes [9] | Not tested | Not used by Pulse | Documented |
| Other chest straps | Bluetooth Heart Rate Service | Expected | Depends on the model. Optional in the standard | Depends on the model | Not used by Pulse | Not tested |
| Apple Watch | Apple Health | Yes | Apple Health stores SDNN, and heartbeat series for some measurements [10] | No | Yes, as saved to Apple Health | Documented |
| Apple Watch, watchOS 11 or later | Pulse on the watch, during a workout | Yes | No | No | The workout, in Apple Health | The watch app runs in the simulator. The live link to the iPhone is **not tested**: it does not work between simulators |
| Oura Ring | Oura, then Apple Health | Yes, not live | Not known | No | Sleep, heart rate, workouts and more [13] | Documented |
| Ultrahuman Ring | Ultrahuman, then Apple Health | Yes, not live | HRV is shared [14] | No | Sources disagree about sleep stages | Reported by others |
| COROS watches | COROS, then Apple Health; Broadcast Heart Rate; files | Yes, live after turning broadcast on [16] | Not tested | Not tested | What COROS shares [15] | Documented |
| Polar watches | Polar Flow, then Apple Health; files | Some models share it live | Not tested | Not tested | What Polar Flow shares | Not tested |
| Other rings and bands | Their app, then Apple Health | Depends on the app | Depends on the app | No | Depends on the app | Not tested |

Pulse never promises a feature because of a device's name. It grants "heartbeat intervals" only after it
has received plausible intervals, and "live heart rate" only after a valid reading.

## How Pulse uses Bluetooth

Pulse uses three services from the Bluetooth standard, and nothing else:

| Service | Used for |
| --- | --- |
| Heart Rate, `0x180D` | Heart rate, R-R intervals, skin contact, energy |
| Battery, `0x180F` | Battery level, when offered |
| Device Information, `0x180A` | Manufacturer, model, firmware and hardware revision. The serial number is not read |

Heart rate is set up first. If a device protects its battery or information values, heart rate is already
running by the time iOS asks about pairing.

## WHOOP 5.0

What public reports say about bands on firmware 50.43.x:

- Without a current certificate signed by WHOOP, a band can stop handing over its stored recordings,
  even though it still answers other requests [1][2]. Reports disagree on whether the firmware version or
  the age of the certificate decides it.
- The standard Heart Rate Service kept working in those reports, with heart rate and R-R intervals and
  without pairing [1][2]. One user logged about 42,000 heart rate notifications over a night of nearly
  13 hours [2].
- A published packet, `10 51 E5 02 EC 02`, decodes to 81 bpm with intervals of 723.6 and 730.5 ms. It is
  one of Pulse's parser tests.
- Nobody has shown whether a new or reset band sends heart rate before the broadcast setting has been
  turned on once in the WHOOP app [1]. WHOOP's help article asks users to turn that setting on [3].
- One report about firmware 50.44.1.0 on a WHOOP MG describes no heart rate packets during a
  30-second test [1]. **A firmware update could therefore end what works today.**

What this means in Pulse:

- Pulse records only while your iPhone is in range and connected. Time out of range is a gap, and is
  shown as one.
- Recovery, strain and sleep are Pulse's own calculations. WHOOP's scores are not available.
- If the band connects but stays silent, Pulse says so and suggests what to check.

Pulse does not implement WHOOP's proprietary service, present or request certificates, change firmware or
work around restrictions. This is a design decision, not a missing feature. See Decision 8 in
[ARCHITECTURE.md](ARCHITECTURE.md).

## Garmin Forerunner 965

**Live, during a workout or a rest measurement.** On the watch, hold the menu button and choose Health &
Wellness, Wrist Heart Rate, Broadcast Heart Rate, then press START. It can also start automatically with an
activity. Garmin notes that this reduces battery life [4]. Garmin's support site lists the Forerunner 965
among the watches that broadcast over Bluetooth [5]. We saw that list only as a search excerpt, because the
page blocks automated reading.

**R-R intervals.** The manual does not mention them. Owners of the Forerunner 745 [6] and 255 [7] reported
that HRV apps received none. Those threads are old and about other models, so Pulse checks instead of
assuming. Expect heart rate only.

**Everything else, through Apple Health.** In Garmin Connect, allow sharing with Apple Health. According to
search excerpts of Garmin's article [8]: data is sent only while Garmin Connect is open in the foreground,
timed activities pass on only their highest and lowest heart rate, and up to two weeks of history is added
at first. We found no source that says Garmin shares HRV, and other apps report that it does not [17].

**A workout in full detail.** On the Garmin Connect website, export the original file of an activity and open it in Pulse. The
FIT file holds the route, heart rate, power and cadence that Apple Health does not receive.

## Chest straps

The best choice for HRV. The standard makes R-R intervals optional, but straps that measure the heart's
electrical signal commonly send them. The Polar SDK documents them for the H10 [9]. Some straps accept only
one Bluetooth connection, so a watch or gym machine can keep Pulse out.

## Apple Watch

Pulse reads sleep, HRV and history from Apple Health. Apple Health delivers HRV as SDNN, while R-R recordings yield RMSSD.
These are different measurements, and Pulse never mixes them in one baseline.

An Apple Watch does not broadcast heart rate over Bluetooth. For live heart rate Pulse has a small app on the watch. It runs an
ordinary workout session, saves the workout to Apple Health, and shares the session with the iPhone through Apple's own
mirroring. Start on either device:

- Started on the iPhone: Pulse opens on the watch, the iPhone keeps the record, and the watch adds heart rate.
- Started on the watch: the iPhone shows that it is running, and receives the finished workout through Apple Health. This also
  works without the iPhone nearby.

Swims are not offered on the watch, because they need the water lock and lap detection. The Workout app records them, and they
arrive through Apple Health.

**Not verified:** the link between watch and iPhone. Apple's mirroring does not work between simulators [18], so it needs two
real devices. The watch app itself, with simulated heart rate, passes its tests in the simulator.

## Limits set by iOS

These apply to every Bluetooth sensor. They come from Apple's technical note on Bluetooth restoration [11].

| Situation | Does recording resume by itself? |
| --- | --- |
| App in the background, phone locked | Yes, as long as the sensor sends |
| iOS removed the app from memory, or it crashed | Yes |
| **You force quit Pulse** | **No. Open Pulse again** |
| iPhone restarted | Yes, after you unlock it once |
| Bluetooth switched off and on in Settings | Not if the app is no longer in memory. Open Pulse again |
| Control Center Bluetooth button or Airplane Mode | Same as above on iOS 26 and later |

On iOS 26 and later, Apple exempts apps that set up their accessory with AccessorySetupKit from some of
these limits. Pulse does not use it.

## Sources

1. [OpenStrap/edge issue 673](https://github.com/OpenStrap/edge/issues/673): user reports on WHOOP firmware 50.43.x and 50.44.1.0, including the example packet.
2. [ryanbr/noop issue 2890](https://github.com/ryanbr/noop/issues/2890): user reports of live heart rate and R-R continuing without history.
3. [WHOOP support, Heart Rate Broadcast](https://support.whoop.com/s/article/Heart-Rate-Broadcast): read as a search excerpt.
4. [Garmin Forerunner 965 manual, Broadcasting Heart Rate Data](https://www8.garmin.com/manuals-apac/webhelp/forerunner965/EN-SG/GUID-6A7D55B6-EBC0-4235-8970-FE3795630EEF-8656.html).
5. [Garmin support, Can Garmin Wearables Broadcast Heart Rate Data?](https://support.garmin.com/en-US/?faq=Zj1947s6pqAHzBCAhLhrC9): read as a search excerpt.
6. [Garmin forum, Forerunner 745, Broadcast Heart Rate R-R intervals?](https://forums.garmin.com/sports-fitness/running-multisport/f/forerunner-745/243411/broadcast-heart-rate-r-r-intervals)
7. [Garmin forum, Forerunner 255, Broadcast HRV R-R intervals](https://forums.garmin.com/sports-fitness/running-multisport/f/forerunner-255-series/318216/bug-broadcast-hrv-r-r-intervals)
8. [Garmin support, sharing Garmin Connect data with Apple Health](https://support.garmin.com/en-US/?faq=lK5FPB9iPF5PXFkIpFlFPA): read as a search excerpt.
9. [Polar BLE SDK](https://github.com/polarofficial/polar-ble-sdk): product documentation for the H10. Read as a search excerpt.
10. [Apple, HKHeartbeatSeriesSample](https://developer.apple.com/documentation/healthkit/hkheartbeatseriessample)
11. [Apple, TN3115: Bluetooth State Restoration app relaunch rules](https://developer.apple.com/documentation/technotes/tn3115-bluetooth-state-restoration-app-relaunch-rules)
12. Developer pages: [WHOOP](https://developer.whoop.com/docs/developing/oauth), [Oura](https://cloud.ouraring.com/v2/docs), [Ultrahuman](https://www.ultrahuman.com/developers/), [COROS](https://support.coros.com/hc/en-us/articles/53181766856724-Partner-API-Access), [Suunto](https://apizone.suunto.com/faq). Garmin: [DC Rainmaker, October 2026](https://www.dcrainmaker.com/2026/10/garmin-connect-api-revamps-connect-developer.html).
13. [Oura support, Apple Health](https://support.ouraring.com/hc/en-us/articles/360025438734)
14. [Ultrahuman, HRV in Apple Health](https://www.ultrahuman.com/blog/how-to-access-your-hrv-data-on-apple-health/). Third parties disagree on sleep stages: [one](https://trainconstant.com/blog/ultrahuman-apple-health), [two](https://askvora.com/wearables/ultrahuman-ring).
15. [COROS support, connecting Apple Health](https://support.coros.com/hc/en-us/articles/360041549551-Connecting-Apple-Health-with-COROS-App)
16. [COROS support, broadcasting heart rate](https://support.coros.com/hc/en-us/articles/4416375759508-Using-Virtual-Run)
17. [Livity](https://livity-app.com/en/blog/connect-garmin-to-apple-health) and [Constant](https://trainconstant.com/blog/garmin-apple-health): other apps' experience, not Garmin's statement.
18. [Apple developer forum, mirroring sample does not work with simulators](https://developer.apple.com/forums/thread/765469)

Only the issue reports were used from the projects behind sources 1 and 2. Their source code was not read.
