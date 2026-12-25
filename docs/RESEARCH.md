# Research

Checked in December 2026. "Read" means we read the page. "Excerpt" means we only saw a search excerpt,
usually because the site blocks automated reading. Device findings with their own sources are in
[DEVICE_COMPATIBILITY.md](DEVICE_COMPATIBILITY.md); formulas are in [ALGORITHMS.md](ALGORITHMS.md).

## Existing open source apps for WHOOP

| Project | Licence | What we used |
| --- | --- | --- |
| [OpenStrap Edge](https://github.com/OpenStrap/edge), Dart and Flutter, v0.14.0 | AGPL-3.0 | README, licence, release notes, issues (read) |
| [NOOP](https://github.com/ryanbr/noop), Swift, v12 | PolyForm Noncommercial 1.0.0 | README, licence, release notes, issues (read) |

Both licences are incompatible with an MIT project, so **no source code from either was read or copied**.
We used what their users report.

### Firmware 50.43.x and stored history

- Bands on firmware 50.43.x can refuse to hand over stored recordings without a certificate that WHOOP
  signs for one band and that lasts about 45 days ([Edge #673](https://github.com/OpenStrap/edge/issues/673),
  [NOOP #2890](https://github.com/ryanbr/noop/issues/2890)). In one report, history stopped exactly 45 days
  after a membership ended.
- In the same reports the standard Bluetooth Heart Rate Service kept streaming heart rate and R-R
  intervals, without pairing.
- There is one contrary report about firmware 50.44.1.0. Whether a reset band broadcasts before the setting
  was ever turned on is unknown.

**Decision.** Pulse uses the standard service only. It does not forge or request certificates, does not
change firmware and does not speak the proprietary protocol. The cost is real: nothing is recorded while the
iPhone is out of range, and skin temperature, SpO2 and steps from the band are not available over this route.

### What users of these apps struggle with

| Reported problem | What Pulse does |
| --- | --- |
| Effort reads too high for light activity (NOOP #2438) | Heart rate below 30% of reserve adds nothing to strain |
| Scores update slowly in the background (NOOP #1538) | Only changed days are recalculated, in milliseconds per day |
| Workout and daily totals disagree (NOOP #950) | A workout's strain and the day's strain use the same minutes and the same formula |
| "Not enough history yet" for values that can never arrive (NOOP #1617) | The reason names the missing input, and says when no source provides it |
| R-R ticks read as milliseconds (NOOP #1505) | The parser converts 1/1024 s once, with tests from published packets |
| Several sleep periods in a night are missed (Edge #1316) | Segments are grouped into sessions with gaps up to an hour, and can be corrected |
| "Connected" without any data | Link state and data freshness are separate, with their own steps to fix each |
| Steps and energy counted twice | Apple Health's merged totals are used; sources are never added up |

## Commercial apps

[Bevel](https://apps.apple.com/us/app/id6456176249) (excerpt) combines recovery, sleep, strain, stress and
nutrition from Apple Health, with a paid tier. Reviews such as
[lifestack.ai](https://lifestack.ai/blog/bevel-app-review) (excerpt) like the clear daily view and criticise
vague AI advice. WHOOP needs a membership for its scores. We took two lessons: one clear daily answer, and
advice that always shows its reason. No design, copy or asset was taken from either.

## Apple platforms

- iOS 27 adds an RMSSD type to HealthKit (`heartRateVariabilityRMSSD`). Confirmed in the iOS 27 SDK headers.
  Pulse reads it when available. SDNN and RMSSD never share a baseline.
- HealthKit does not tell an app that reading was denied. Empty results are therefore described as "no
  readable data", with directions, and never as "denied".
- `HKStatisticsCollectionQuery` merges overlapping sources. Pulse uses it for steps, energy and distance.
- An app that was force quit is not relaunched for Bluetooth events. This cannot be worked around, so the
  app says so. See Apple's TN3115.
- `completeUntilFirstUserAuthentication` is the strongest file protection that still allows writing while
  the iPhone is locked.

- An Apple Watch does not offer the Bluetooth Heart Rate Service, and WatchConnectivity alone does not keep an app running. A workout
  session on the watch, mirrored to the iPhone, is the supported way to live heart rate
  ([WWDC 2025](https://developer.apple.com/videos/play/wwdc2025/322)). Apps without such a session only read what the watch saves to
  Apple Health, minutes later.
- Mirroring fails between simulators with "Remote device is unreachable"
  ([forum](https://developer.apple.com/forums/thread/765469)). Confirmed here with iOS 27.0 and watchOS 27.3: the link reports that
  it started, then no message arrives.

## Wearables other than WHOOP

- Brand clouds need a client secret or a partner contract. See the sources in
  [DEVICE_COMPATIBILITY.md](DEVICE_COMPATIBILITY.md#sources).
- FIT is a documented binary format ([protocol](https://developer.garmin.com/fit/articles/fit-protocol/fit_protocol.html)). Pulse has its own
  decoder for the messages of an activity; field numbers were checked against Garmin's public
  [profile](https://github.com/garmin/fit-python-sdk/blob/main/garmin_fit_sdk/profile.py). No SDK code is included.
- Which sports to add followed from what people record most, for example
  [Strava's yearly report](https://the5krunner.com/2026/12/01/quick-read-strava-year-in-sport/), and from the kinds Apple Health knows.

## Physiology

| Topic | Source | Use |
| --- | --- | --- |
| HRV measures and recording length | Task Force of the ESC and NASPE, 1996 | RMSSD from clean beat pairs, five-minute windows |
| Short recordings | [Sports Medicine and EJAP studies](https://link.springer.com/article/10.1007/s00421-012-2354-4), [PMC3936188](https://pmc.ncbi.nlm.nih.gov/articles/PMC3936188/) (excerpts) | A one to five minute morning measurement |
| HRV in athletes | [Australian Institute of Sport guide](https://www.ais.gov.au/) (excerpt) | Compare with your own rolling range, on a log scale |
| Training impulse | Banister; discussion in [Frontiers in Physiology 2020](https://www.frontiersin.org/articles/10.3389/fphys.2020.00480/full) (excerpt) | Strain |
| Acute and chronic load | Same, and its critics | Shown as context with a guide range. Never as an injury prediction |
| Wearable sleep staging and heart rate | [arXiv 2508.11613](https://arxiv.org/abs/2508.11613) (excerpt) | Stages are labelled as estimates; Pulse never invents its own |

## Libraries

[GRDB 7](https://github.com/groue/GRDB.swift) (MIT) is the only third-party dependency. SwiftData was
considered and rejected: the app writes one row per second, needs unique keys across three columns,
transactional rollups and a backup API, and has to be testable without a simulator.
