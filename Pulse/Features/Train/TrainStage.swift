#if DEBUG
import Foundation
import PulseCore
import PulseServices
import PulseStore

/// Launch arguments that open the demo in a given state, for screenshots and UI tests:
/// `-workout run|paused|ski|strength|rest|hiit|stale|unreadable`, `-review`, `-train history|records|run|ski|strength|imported|exercise:<id>`.
enum TrainStage {
    private static func value(_ name: String) -> String? {
        let arguments = ProcessInfo.processInfo.arguments
        guard arguments.contains("-demo"), let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    /// A saved session that this version cannot read.
    static func storeUnreadable(in database: PulseDatabase) async {
        if value("-workout") == "unreadable" { try? await database.saveActiveSession(Data("newer".utf8)) }
    }

    static var showsReview: Bool { ProcessInfo.processInfo.arguments.contains("-review") }

    static func session(now: Date, database: PulseDatabase, reference: StrengthReference) async -> WorkoutSession? {
        guard let session = await made(now: now, database: database, reference: reference) else { return nil }
        // The minutes before the launch, as if the sensor had been worn.
        let peak: Double = session.activity == .strength ? 118 : 156
        let end = min(now, session.lastActivity)
        let samples = stride(from: 0, to: (end > session.start ? end : now).timeIntervalSince(session.start), by: 5).map { second in
            HeartRateSample(timestamp: session.start.addingTimeInterval(second), bpm: (peak - 70 * exp(-second / 180) + 9 * sin(second / 75)).rounded(),
                            sourceID: SourceID("demo.sensor"), origin: .simulation)
        }
        _ = try? await database.insert(heartRate: samples)
        return session
    }

    private static func made(now: Date, database: PulseDatabase, reference: StrengthReference) async -> WorkoutSession? {
        let zone = TimeZone.current.identifier
        switch value("-workout") {
        case "run"?, "paused"?:
            var session = WorkoutSession(activity: .outdoorRun, start: now.addingTimeInterval(-1_570), timeZoneIdentifier: zone)
            for second in 0..<1_570 {
                let date = session.start.addingTimeInterval(Double(second))
                if second == 700 { session.pause(at: date) }
                if second == 760 { session.resume(at: date) }
                session.add(SimulatedLocationSource.point(at: date, activity: .outdoorRun))
            }
            if value("-workout") == "paused" { session.pause(at: now) }
            return session
        case "ski"?: return ski(from: now.addingTimeInterval(-3_600), to: now)
        case "strength"?, "rest"?:
            guard let template = try? await database.templates().first(where: { $0.name == "Push" }) else { return nil }
            await reference.loadLibrary()
            await reference.loadPrevious(template.entries.map(\.exerciseID), excluding: nil, before: now)
            var session = WorkoutSession(activity: .strength, title: template.name, start: now.addingTimeInterval(-1_020), timeZoneIdentifier: zone,
                                         strength: StrengthLog(template: template, previous: reference.previous), templateID: template.id)
            for (index, id) in session.strength.performanceOrder.prefix(4).enumerated() {
                session.completeSet(id, at: now.addingTimeInterval(Double(index - 3) * 200 - 20))
            }
            if value("-workout") == "strength" { session.endRest() }
            return session
        case "hiit"?:
            return WorkoutSession(activity: .hiit, start: now.addingTimeInterval(-1_130), timeZoneIdentifier: zone)
        case "stale"?:
            var session = WorkoutSession(activity: .indoorRun, start: now.addingTimeInterval(-34_000), timeZoneIdentifier: zone)
            session.note(session.start.addingTimeInterval(2_460))
            return session
        default: return nil
        }
    }

    static func ski(from start: Date, to end: Date) -> WorkoutSession {
        var session = WorkoutSession(activity: .downhillSkiing, start: start, timeZoneIdentifier: TimeZone.current.identifier)
        for second in stride(from: 0, to: end.timeIntervalSince(start), by: 2) {
            session.add(SimulatedLocationSource.point(at: start.addingTimeInterval(second), activity: .downhillSkiing))
        }
        return session
    }

    /// A morning on the slopes that is already stored.
    static func storeSki(in database: PulseDatabase, now: Date) async {
        let end = now.addingTimeInterval(-7_200)
        var session = ski(from: end.addingTimeInterval(-5_400), to: end)
        session.finish(at: end)
        guard let workout = session.workout(sourceID: .derived) else { return }
        try? await database.save(workout: workout, sets: [], route: session.track.points)
    }

    /// The demo has no workout from another app.
    static func imported(now: Date) -> Workout {
        let start = now.addingTimeInterval(-5 * 3_600)
        var workout = Workout(id: UUID(uuidString: "7E1D3C52-0B3B-4C57-9B0D-2F1A5B8C9D10") ?? UUID(), activity: .cycling, start: start, end: start.addingTimeInterval(3_120),
                       timeZoneIdentifier: TimeZone.current.identifier, origin: .imported, sourceID: .healthKitMerged, distanceMeters: 21_400,
                       activeEnergyKilocalories: 512, elevationGainMeters: 164, averageHeartRate: 132, maximumHeartRate: 158)
        workout[.averagePower] = 186
        workout[.cyclingCadence] = 84
        workout[.maximumSpeed] = 14.6
        return workout
    }

    /// Where the Train tab goes first.
    static func route(among workouts: [Workout]) -> Route? {
        func first(_ matches: (Workout) -> Bool) -> Route? { workouts.first(where: matches).map { .workout($0.id) } }
        return switch value("-train") {
        case "history"?: .workoutHistory
        case "records"?: .records
        case "run"?: first { $0.activity == .outdoorRun }
        case "ski"?: first { $0.activity == .downhillSkiing }
        case "strength"?: first { $0.activity == .strength }
        case "imported"?: first { $0.origin == .imported }
        case let name? where name.hasPrefix("exercise:"): .exercise(String(name.dropFirst(9)))
        default: nil
        }
    }

    /// `-train log|library|template` opens a sheet instead. Given once, so going back does not open it again.
    static func takeSheet() -> String? {
        defer { wasTaken = true }
        return wasTaken ? nil : value("-train")
    }

    private static var wasTaken = false
}
#endif
