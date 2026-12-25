# Pulse

Know your normal. Pulse is a native iPhone app for recovery, sleep, strain, training and habits. It compares you
with your own usual range, shows how every number came about, and keeps everything on your iPhone.

- **No account, server, subscription or tracking.** MIT licensed.
- **Works with what you wear.** Apple Watch, Garmin, WHOOP, Oura, Ultrahuman, COROS, Polar and anything else that shares with
  Apple Health, broadcasts heart rate over Bluetooth or exports FIT, TCX or GPX files. Several at once is fine.
- **Tracks the sport you do.** More than 40 activities, from runs and lifts on skis to power on the bike, on the iPhone or an Apple Watch.
- **Honest.** Missing data stays missing. Every score lists its inputs, coverage and confidence.

> Pulse is for general wellness. It is not a medical device. It is independent and not affiliated with any
> of the makers named here. Hardware testing has only just begun; see [device compatibility](docs/DEVICE_COMPATIBILITY.md).

<img src="docs/images/today.jpg" width="160" alt="Today with recovery, sleep and strain">
<img src="docs/images/sleep.jpg" width="160" alt="A night with its stages">
<img src="docs/images/recovery.jpg" width="160" alt="What shaped the recovery score">
<img src="docs/images/run.jpg" width="160" alt="A run with its route">
<img src="docs/images/strength.jpg" width="160" alt="Logging sets">
<img src="docs/images/trends.jpg" width="160" alt="Trends">

Screens from the demo. The numbers are simulated.

## Try it

You need a Mac with Xcode 27 or later. The simulator needs no Apple account.

1. Open `Pulse.xcodeproj`.
2. Choose the **Pulse Demo** scheme and an iPhone simulator, then press Run.

The demo fills a separate database with four months of simulated data and connects a simulated sensor.
Under **Sensor > Try another situation** it can lose contact, go out of range, send nothing or have Bluetooth denied.
Bluetooth does not exist in the simulator, so real sensors need a real iPhone.

## Install on your iPhone

1. Copy the signing template and edit it:

   ```bash
   cp Config/Local.example.xcconfig Config/Local.xcconfig
   ```

   Set `DEVELOPMENT_TEAM` to your team ID (Xcode, Settings, Accounts; or developer.apple.com, Membership) and
   `PULSE_BUNDLE_PREFIX` to something of your own, such as `com.yourname`. The app, widget, watch app and
   App Group identifiers follow from it.
2. On the iPhone, turn on Settings, Privacy & Security, Developer Mode, and restart.
3. Connect the iPhone, open `Pulse.xcodeproj`, choose the **Pulse** scheme and your iPhone, and press Run. Xcode
   registers the identifiers and creates the profiles.
4. With a free Apple account, trust the developer under Settings, General, VPN & Device Management. A free
   account's app stops opening after seven days until you run it again from Xcode, and may not offer every
   capability below. A paid developer account avoids both.

### Capabilities

| Capability | Target | Why |
| --- | --- | --- |
| HealthKit | Watch app | Run and save a workout |
| Background modes: workout processing, location | Watch app | Keep measuring, and follow an outdoor route, during a workout with the wrist down |
| HealthKit, with background delivery | App | Import from Apple Health, optional workout export |
| App Groups | App and widget | A small file with rounded scores for the widgets |
| Background modes: Bluetooth, location | App | Record from the sensor while locked; follow a route during a workout you started |

If signing fails because of a capability, open the target's Signing & Capabilities tab, where Xcode names the
problem. The permissions the app asks for, and when, are listed in [docs/PRIVACY.md](docs/PRIVACY.md).

### Connect your wearable

**Settings > Connect your wearable** explains the steps for each brand. Connect Apple Health first: sleep, HRV and history from
almost every wearable arrive that way. When iOS asks how far back Pulse may read, choose all recorded data.

### Use an Apple Watch

Install Pulse on the watch from the Watch app on your iPhone. Start a workout on either device. The live link between the two has not
been tested on real devices yet.

### Connect a WHOOP

Turn on heart rate broadcast for the band in the WHOOP app if it offers the setting, close the WHOOP app, then use
Search for sensors in Pulse. Pulse receives live heart rate and, if the band sends them, heartbeat intervals. It
cannot read recordings stored on the band. Work through
[docs/PHYSICAL_DEVICE_TESTING.md](docs/PHYSICAL_DEVICE_TESTING.md) once to see what your band and firmware do.

### Connect a Garmin Forerunner 965

Use Broadcast Heart Rate on the watch for live heart rate, and share Garmin Connect with Apple Health for sleep and
daily data.

## Develop

`xcodegen generate` recreates the project after files are added. The logic lives in Swift packages that build and
test on macOS. See [AGENTS.md](AGENTS.md), [CONTRIBUTING.md](CONTRIBUTING.md) and [docs/TESTING.md](docs/TESTING.md).

| Document | Contents |
| --- | --- |
| [ARCHITECTURE](docs/ARCHITECTURE.md) | Structure, decisions, contracts |
| [ALGORITHMS](docs/ALGORITHMS.md) | Every formula with its limits |
| [DATA_MODEL](docs/DATA_MODEL.md) | Tables, invariants, migrations |
| [HEALTHKIT](docs/HEALTHKIT.md) | What is read and written, and how |
| [DEVICE_COMPATIBILITY](docs/DEVICE_COMPATIBILITY.md) | What is known about each device |
| [PRIVACY](docs/PRIVACY.md) | Storage, permissions, what leaves the iPhone |
| [RESEARCH](docs/RESEARCH.md) | Findings and sources |
| [KNOWN_LIMITATIONS](docs/KNOWN_LIMITATIONS.md) | What it cannot do |
| [IMPLEMENTATION_STATUS](docs/IMPLEMENTATION_STATUS.md) | Checklist |

## TestFlight

Releases run through the [`asc`](https://github.com/rorkai/App-Store-Connect-CLI) CLI (`brew install asc`), defined in
`.asc/workflow.json`. Run from the repo root.

```bash
asc workflow run check
```

`check` makes an unsigned Release archive: no Apple account, no upload.

```bash
asc workflow run testflight GROUP:"Internal" NOTES:"What changed"
```

`testflight` signs, uploads, waits for processing, then sets the notes and adds the build to that **internal** group
(both optional). It never submits for review and refuses external groups. It uploads for real: agents ask the owner first.

- Once per Mac: `asc auth login` with an App Manager team key, and Xcode signed in to the team (it does the signing).
- Once per app: create the app record on the App Store Connect website.
- It stops on uncommitted changes. `ALLOW_DIRTY:1` overrides that; agents need the owner's OK to use it.
- The build number is set for the archive automatically (highest build in App Store Connect + 1). The version comes from `MARKETING_VERSION`.
- If a run fails, fix the cause and add `--resume RUN_ID` (printed on failure). It won't upload the same build twice.
  A fresh run makes a new build. After changing code, start fresh.
