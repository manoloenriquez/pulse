import Foundation
import Testing
@testable import PulseCore

struct ActivityTests {
    private func workout(_ activity: ActivityType, _ title: String? = nil) -> Workout {
        Workout(activity: activity, title: title, start: Date(timeIntervalSince1970: 0), end: Date(timeIntervalSince1970: 3600),
                timeZoneIdentifier: "UTC", origin: .imported, sourceID: "a")
    }

    /// What the first version would have stored, and what the same workout reads as now.
    @Test(arguments: [
        (ActivityType.custom, "Other workout" as String?, ActivityType.downhillSkiing), (.custom, "Tennis", .tennis), (.custom, "Other workout", .padel),
        (.cardio, nil, .rowing), (.cardio, nil, .elliptical), (.swimming, nil, .openWaterSwimming), (.cycling, nil, .indoorCycling),
        (.custom, "Other workout", .stairClimbing),
    ])
    func `an untouched import takes the better activity`(was: ActivityType, title: String?, now: ActivityType) {
        var again = workout(now)
        again.keepEdits(of: workout(was, title))
        #expect(again.activity == now && again.title == nil && again.importedActivity == now)
    }

    @Test func `edits survive reading again`() {
        // Renamed: the kind was still automatic.
        var again = workout(.downhillSkiing)
        again.keepEdits(of: workout(.custom, "Niseko"))
        #expect(again.activity == .downhillSkiing && again.title == "Niseko")
        // Another kind chosen: nothing changes.
        again = workout(.rowing)
        again.keepEdits(of: workout(.strength, "Erg day"))
        #expect(again.activity == .strength && again.title == "Erg day")

        // Since the source's own words are kept, a cleared name and a choice equal to an old automatic one are recognised.
        var stored = workout(.tennis)
        (stored.importedActivity, stored.importedTitle) = (.tennis, "Club night")
        again = workout(.tennis, "Club night")
        again.keepEdits(of: stored)
        #expect(again.title == nil && again.importedTitle == "Club night")
        stored = workout(.cardio)
        stored.importedActivity = .rowing
        again = workout(.rowing)
        again.keepEdits(of: stored)
        #expect(again.activity == .cardio)
        // A better answer from the source is taken over when nothing was chosen.
        stored = workout(.custom, "Hybrid")
        (stored.importedActivity, stored.importedTitle) = (.custom, "Hybrid")
        again = workout(.crossTraining)
        again.keepEdits(of: stored)
        #expect(again.activity == .crossTraining && again.title == nil)
    }

    @Test func `reading again never removes a value`() {
        var stored = workout(.outdoorRun)
        stored.distanceMeters = 5000
        stored.averageHeartRate = 140
        stored[.steps] = 6000
        var again = workout(.outdoorRun)
        again.averageHeartRate = 142
        again[.averageCadence] = 170
        again.keepEdits(of: stored)
        #expect(again.distanceMeters == 5000 && again.averageHeartRate == 142)
        #expect(again[.steps] == 6000 && again[.averageCadence] == 170)
        again[.steps] = nil
        again[.averageCadence] = .nan
        #expect(again.details == nil)
    }

    @Test func `newer raw values do not make a record unreadable`() throws {
        var value = workout(.padel)
        value[.setsWon] = 0
        let json = String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
        #expect(try JSONDecoder().decode(Workout.self, from: Data(json.utf8)) == value)
        let newer = json.replacingOccurrences(of: "\"padel\"", with: "\"quidditch\"")
        #expect(try JSONDecoder().decode(Workout.self, from: Data(newer.utf8)).activity == .custom)
        #expect(try JSONDecoder().decode([SourceKind].self, from: Data(#"["oura","neuralink"]"#.utf8)) == [.oura, .healthKit])
    }

    @Test func `profiles are complete`() {
        for activity in ActivityType.allCases {
            let profile = activity.profile
            #expect(!profile.title.isEmpty && !profile.symbolName.isEmpty)
            #expect(!profile.tracksRoute || profile.hasDistance)
            #expect(profile.rate == nil || profile.hasDistance)
            #expect(Set(profile.metrics).count == profile.metrics.count)
        }
        #expect(Set(ActivityType.allCases.map(\.title)).count == ActivityType.allCases.count)
        #expect(ActivityType.trailRun.family == ActivityType.indoorRun.family)
        #expect(ActivityType.snowboarding.family == ActivityType.downhillSkiing.family)
        #expect(ActivityType.walk.family != ActivityType.hiking.family)
    }

    @Test func `brands are recognised and keep their place in a saved order`() {
        #expect(SourceKind.writing(bundle: "com.ouraring.oura", product: "iPhone17,1") == .oura)
        #expect(SourceKind.writing(bundle: "com.strava.stravaride", product: "Watch7,5") == .appleWatch)
        #expect(SourceKind.writing(bundle: "com.example.app", product: nil) == .healthKit)
        let old = DataSource(id: "healthkit.com.coros.coros", kind: .healthKit, name: "COROS", bundleIdentifier: "com.coros.coros")
        #expect(old.recognised.kind == .coros && DataSource.healthKitMerged.recognised == .healthKitMerged)

        let oura = DataSource(id: "a", kind: .oura, name: ""), other = DataSource(id: "b", kind: .healthKit, name: "")
        let garmin = DataSource(id: "c", kind: .garmin, name: ""), coros = DataSource(id: "d", kind: .coros, name: "")
        // Saved before Oura was recognised: "other apps" came first, so Oura does too, next to them and ordered by ID.
        let saved = SourcePriority(overrides: [.heartRate: [.healthKit, .garmin]], sleepOrder: [.garmin, .healthKit])
        #expect(saved.ranked([garmin, other, oura], for: .heartRate).map(\.id) == ["a", "b", "c"])
        #expect(saved.ranked([other, garmin, oura], for: nil).map(\.id) == ["c", "a", "b"])
        // Once named, it has its own place.
        let named = SourcePriority(overrides: [.heartRate: [.healthKit, .garmin, .oura]])
        #expect(named.ranked([garmin, oura, other], for: .heartRate).map(\.id) == ["b", "c", "a"])
        #expect(SourcePriority().ranked([other, coros, oura, garmin], for: .hrvRMSSD).map(\.id) == ["c", "a", "d", "b"])
        #expect(Set(SourcePriority.defaultOrder) == Set(SourceKind.allCases))
        #expect(saved.order(for: .heartRate).first == .oura && saved.order(for: .steps) == SourcePriority.defaultOrder)
    }
}
