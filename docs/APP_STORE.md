# Publishing on the App Store

What stands between a TestFlight build and a release. App Store Connect app `6852107086`, bundle ID `com.manoloenriquez.pulse`.
`asc validate --app 6852107086 --version-id <id>` lists what the store itself still misses. Rules were read on 25 December 2026.

`[x]` done, `[ ]` open. **Owner** marks what only the account holder can decide or do.

## 1. Decisions first

- [ ] **Owner.** Public address for the privacy policy and support. Both are required, and the repository is private. Either make the
      repository public or put two pages on a website.
- [ ] **Owner.** The app says it is open source, in onboarding and in Settings. That has to be true on release day: make the
      repository public, or take the claim out.
- [ ] **Owner.** Trader status for the EU (App Store Connect, Business). Needed for free apps too. A trader's address, phone number and
      email are shown on the product page; a free hobby app without income is often not a trade, but the assessment is yours.
- [ ] **Owner.** Countries. Everywhere is the default.

## 2. Changes in the app

- [x] Links to the privacy policy (guideline 5.1.1) and to support in Settings, About. They point at `docs/PRIVACY.md` and
      `docs/SUPPORT.md` on GitHub and **work for others only once the repository is public** and has these files on `main`. The
      addresses are in `ProjectLink`; change them there if the pages move.
- [ ] Store version `1.0` and app version `1.0.0` must read the same. Rename the store version.
- [x] Says what it is not: no diagnosis, no medical advice, consumer sensors (guideline 1.4.1).
- [ ] Link the studies behind the scores inside the app. The formulas are explained there, but the sources are only in the project
      documentation. Guideline 1.4.1 asks for the method behind health measurements.
- [x] States that it is independent of the brands it names (guideline 5.2.1).
- [x] Demo without an account or a sensor, so a reviewer can see every screen (guideline 2.1).
- [x] Purpose texts for every permission. Privacy manifests in the app, the widget and the watch app.
- [x] Encryption declared as exempt.
- [x] Built with a current SDK.

## 3. Tests on real devices

A release is held back by these, not by the store forms. Steps are in [PHYSICAL_DEVICE_TESTING.md](PHYSICAL_DEVICE_TESTING.md).

- [ ] A night with a sensor connected, and a morning with recovery from it (parts 5 and 6)
- [ ] An outdoor run with the iPhone locked: route, distance, pace, Live Activity (part 10)
- [ ] Apple Watch: start on either side, pause, finish, walk out of range (part 11). **Without a watch to test on, ship without the
      watch app.** The live link cannot run in a simulator and has never run at all.
- [ ] One real workout file from Garmin, COROS or another brand (part 12)
- [ ] Battery use over a day and over one hour of workout
- [ ] VoiceOver through onboarding, Today and a workout
- [ ] Update from the TestFlight build to the next one keeps all data
- [ ] A week of TestFlight without a crash

Skiing needs a real day on a slope. Until then the release notes should not praise it.

## 4. Forms in App Store Connect

| Field | Proposed answer |
| --- | --- |
| Category | Health & Fitness. Second category: Sports |
| Price | Free, no purchases |
| Privacy policy URL | `https://github.com/manoloenriquez/pulse/blob/main/docs/PRIVACY.md` |
| Support URL | `https://github.com/manoloenriquez/pulse/blob/main/docs/SUPPORT.md` |
| Copyright | `2026` and the owner's name |
| Content rights | No third-party content |
| Privacy label | **Data Not Collected.** Data that stays on the device does not count as collected |
| Regulated medical device | **No.** Required for Health & Fitness apps in the EEA, the UK and the US |
| Age rating | Health or wellness topics: yes. Medical or treatment information: none. Everything else: none |
| Review contact | **Owner.** Name, phone number and email. Only Apple sees them |

## 5. Listing, draft

**Name** (26 of 30): Pulse: Recovery & Training

**Subtitle** (27 of 30): Private health and workouts

**Keywords** (no brand names, guideline 2.3.7):
`heart rate,hrv,sleep,strain,readiness,wearable,running,strength,gym,log,ski,zones,gpx,fit,journal`

**Description**

> Know your normal. Pulse reads your heart, sleep and training against your own usual range and tells you what that means for today.
>
> RECOVERY, SLEEP AND STRAIN
> See how recovered you are, how you slept and how much you have done. Every score shows what went into it and how sure it is.
>
> WORKS WITH WHAT YOU WEAR
> Pulse reads Apple Health, so it works with most watches, bands and rings that share data there. Heart rate straps and watches that
> broadcast over Bluetooth connect directly. You can also add FIT, TCX and GPX files.
>
> MORE THAN 40 ACTIVITIES
> Each with the numbers that matter: splits and cadence for a run, power for a ride, runs and lifts for a day on skis, sets and
> weights in the gym.
>
> PRIVATE BY DESIGN
> No account, no server, no ads, no tracking. Your data stays on your iPhone, and you can export or delete all of it at any time.
>
> FREE
> No subscription and no purchases.
>
> Pulse is for general wellness. It does not diagnose or treat anything, and its scores are its own estimates. What you see depends on
> what your device measures and shares.

If the watch app ships, add: "Start a workout on your Apple Watch and follow it on your iPhone."

## 6. Screenshots

- [ ] iPhone 6.9 inch, 1320 × 2868, up to ten. The tour on an iPhone 18 Pro Max takes this size. Order: Today, Recovery, Sleep, a run
      with its map, strength, skiing, Trends, privacy.
- [ ] Apple Watch 46 mm, 416 × 496, if the watch app ships.
- [ ] They show the demo. Say "sample data" in the caption, and never show simulated numbers as someone's results.
- [ ] No brand names or logos of other companies.

## 7. Notes for the reviewer, draft

> Pulse needs no account. To see every screen without a sensor, tap "Look around with demo data" on the first screen. The demo is
> marked as simulated and is stored separately. It writes nothing to Apple Health.
>
> Bluetooth in the background: records heart rate from a standard Bluetooth sensor (service 0x180D) that the user connected, also with
> the screen locked. The attached video shows it with a real sensor.
>
> Location in the background: only during an outdoor workout the user started, to draw its route. It stops with the workout.
>
> HealthKit: reads the types the user selects to calculate the scores on the device. Writes only workouts the user recorded, after a
> separate switch. Nothing is sent anywhere; the app has no networking code.
>
> The scores are wellness estimates. Settings, "How the numbers are made" explains each formula.

- [ ] **Owner.** Record the video: connect a sensor, lock the iPhone, unlock it, show the uninterrupted chart.

## 8. Release

- [ ] `asc validate` reports nothing blocking
- [ ] CHANGELOG has the date
- [ ] Release by hand after approval, not automatically
- [ ] **Owner.** Final OK to submit

## Sources

[Review guidelines](https://developer.apple.com/app-store/review/guidelines/) ·
[Screenshot sizes](https://developer.apple.com/help/app-store-connect/reference/app-information/screenshot-specifications/) ·
[Medical device status](https://developer.apple.com/help/app-store-connect/manage-app-information/declare-regulated-medical-device-status) ·
[EU trader status](https://developer.apple.com/help/app-store-connect/manage-compliance-information/manage-european-union-digital-services-act-trader-requirements) ·
[Privacy details](https://developer.apple.com/app-store/app-privacy-details/) ·
[Upcoming requirements](https://developer.apple.com/news/upcoming-requirements/)
