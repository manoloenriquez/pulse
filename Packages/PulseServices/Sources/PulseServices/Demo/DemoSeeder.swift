import Foundation
import PulseCore
import PulseStore

public extension SettingKey where Value == LocalDay? {
    /// Last day for which demo data was generated.
    static var demoSeededDay: Self { SettingKey(PulseDatabase.demoMarker, defaultValue: nil) }
}

extension SettingKey where Value == Date? {
    /// Set while the demo waits for a night that was not over when it was built.
    static var demoNightEnd: Self { SettingKey("demo.nightEnd", defaultValue: nil) }
}

/// Fills an empty *demo* database with raw measurements. The engine then computes every score.
public struct DemoSeeder: Sendable {
    let database: PulseDatabase

    public init(database: PulseDatabase) { self.database = database }

    /// Regenerates from scratch when the demo is new or was built on an earlier day.
    public func seedIfNeeded(now: Date = Date(), timeZone: TimeZone = .current, dayCount: Int = 120,
                             progress: @Sendable (Double) -> Void = { _ in }) async throws {
        // Before that person gets up, the demo still shows the day before.
        let wake = Self.profile(now: now).typicalWakeMinutes
        let today = TimeZoneTimeline(timeZone: timeZone, dayStarts: DayStarts(usualWakeMinutes: wake)).day(for: now)
        guard try await database.setting(.demoSeededDay) != today else { return }
        if let end = try await database.setting(.demoNightEnd), now < end, now > end.addingTimeInterval(-86_400) { return }
        try await database.deleteEverything()
        let physiology = DemoPhysiology(now: now, homeTimeZone: timeZone, dayCount: dayCount)
        for source in DemoPhysiology.sources { try await database.upsert(source: source) }
        for change in physiology.timeline.changes {
            try await database.recordTimeZone(change.timeZone, at: change.from == .distantPast ? now.addingTimeInterval(-400 * 86_400) : change.from)
        }
        try await database.setSetting(.profile, Self.profile(now: now))
        for template in Self.templates { try await database.save(template: template) }

        var nightEnd = Date.distantPast
        try await physiology.forEachDay { index, day in
            _ = try await database.insert(heartRate: day.heartRate)
            try await database.insert(rr: day.rr)
            try await database.upsert(quantities: day.quantities)
            for session in day.sleep { try await database.upsert(sleep: session) }
            nightEnd = day.nightEnd
            for workout in day.workouts {
                try await database.save(workout: workout)
                if let sets = day.sets[workout.id] { try await database.save(sets: sets, for: workout.id) }
                if let route = day.routes[workout.id] { try await database.append(route: route, to: workout.id) }
            }
            for answer in day.answers { try await database.save(answer: answer) }
            for gap in day.gaps { try await database.insert(gap: gap) }
            progress(Double(index + 1) / Double(physiology.dayCount))
        }
        // Built before last night was over, it is built once more afterwards.
        let isWaiting = nightEnd > now
        if isWaiting { try await database.setSetting(.demoNightEnd, nightEnd) }
        try await database.setSetting(.demoSeededDay, isWaiting ? physiology.today - 1 : physiology.today)
    }

    static func profile(now: Date) -> UserProfile {
        UserProfile(name: "Sam", birthDate: now.addingTimeInterval(-34.4 * 365.2425 * 86_400), sex: .male, heightMeters: 1.79,
                    bodyMassKilograms: 76, manualMaximumHeartRate: DemoPhysiology.maximumHeartRate, goals: [.buildFitness, .sleepBetter],
                    weeklyTrainingDays: 5, sleepGoalMinutes: 470, typicalBedtimeMinutes: 23 * 60, typicalWakeMinutes: 6 * 60 + 50)
    }

    static let templates: [WorkoutTemplate] = ["push", "pull", "legs"].map { key in
        let lifts = DemoPhysiology.lifts[key] ?? []
        return WorkoutTemplate(name: key.prefix(1).uppercased() + key.dropFirst(), entries: lifts.enumerated().map { index, lift in
            .init(exerciseID: lift.exercise, supersetGroup: index >= 2 ? 1 : nil, warmupSets: index == 0 ? 2 : 0, workingSets: 3,
                  targetReps: lift.reps, targetWeightKilograms: lift.start, restSeconds: index < 2 ? 150 : 75)
        })
    }
}
