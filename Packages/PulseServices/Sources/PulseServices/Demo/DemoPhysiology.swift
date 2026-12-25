import Foundation
import PulseCore

/// Everything a set of sensors and a diligent user would have recorded on one day.
/// Contains raw inputs only: every score shown in demo mode is computed by the real engine.
struct DemoDay: Sendable {
    var day: LocalDay
    var heartRate: [HeartRateSample] = []
    var rr: [RRRun] = []
    var quantities: [QuantitySample] = []
    var sleep: [SleepSession] = []
    /// When this day's night is over, whether or not it was recorded.
    var nightEnd = Date.distantPast
    var workouts: [Workout] = []
    var sets: [UUID: [ExerciseSet]] = [:]
    var routes: [UUID: [RoutePoint]] = [:]
    var answers: [JournalAnswer] = []
    var gaps: [RecordingGap] = []
}

/// A deterministic simulated person.
///
/// Causes precede effects: alcohol, late caffeine, hard training, short sleep and an illness
/// shift the following night's heart rate, HRV and sleep. Insights and recovery in demo mode
/// therefore find relationships that really are in the data.
struct DemoPhysiology: Sendable {
    static let sensorID = SourceID("demo.sensor")
    static let phoneID = SourceID("demo.phone")
    static let sources = [
        DataSource(id: sensorID, kind: .simulated, name: "Demo sensor"),
        DataSource(id: phoneID, kind: .simulated, name: "Demo iPhone"),
    ]
    static let maximumHeartRate = 188.0

    let today: LocalDay
    let now: Date
    let timeline: TimeZoneTimeline
    let dayCount: Int
    let seed: UInt64

    init(now: Date, homeTimeZone: TimeZone, dayCount: Int = 120, seed: UInt64 = 0x50_55_4C_53_45) {
        self.now = now
        self.dayCount = max(dayCount, 95)
        self.seed = seed
        let today = LocalDay(now, in: homeTimeZone)
        self.today = today
        let away = Self.travelZone(from: homeTimeZone)
        // Away from 45 to 38 days ago; both changes happen in the middle of the day.
        self.timeline = TimeZoneTimeline(changes: [
            .init(from: .distantPast, timeZoneIdentifier: homeTimeZone.identifier),
            .init(from: (today - 45).start(in: homeTimeZone).addingTimeInterval(13 * 3600), timeZoneIdentifier: away.identifier),
            .init(from: (today - 38).start(in: away).addingTimeInterval(14 * 3600), timeZoneIdentifier: homeTimeZone.identifier),
        ])
    }

    /// Roughly five to eight hours from home, whichever way.
    private static func travelZone(from home: TimeZone) -> TimeZone {
        let offset = home.secondsFromGMT() / 3600
        let identifier = switch offset {
        case ...(-3): "Europe/London"
        case -2...3: "America/New_York"
        default: "Europe/Paris"
        }
        return TimeZone(identifier: identifier) ?? .gmt
    }

    // MARK: Plan

    enum Session { case push, pull, legs, easyRun, intervals, longRun, golf, mobility, ride }

    private struct Plan {
        var session: Session?
        var drinks = 0
        var coffees = 2.0
        var lastCoffee = 11 * 60
        var lateMeal = false
        var ill = false
        var worn = true
        var hasIntervals = true
        var meditated = false
        var travelling = false
        var napped = false
    }

    private func plan(_ index: Int) -> Plan {
        let ago = dayCount - 1 - index
        var random = SeededRandom(seed: seed, stream: index)
        var plan = Plan()
        let weekday = (today - ago).isoWeekday
        plan.session = switch weekday {
        case 1: .push
        case 2: .easyRun
        case 3: .pull
        case 4: random.chance(0.4) ? .mobility : nil
        case 5: random.chance(0.6) ? .legs : .intervals
        case 6: random.chance(0.3) ? .golf : .longRun
        default: random.chance(0.2) ? .ride : nil
        }
        if random.chance(0.11) { plan.session = nil }
        let isWeekend = weekday == 5 || weekday == 6
        plan.drinks = random.chance(isWeekend ? 0.55 : 0.13) ? Int(random.uniform(1...4)) : 0
        plan.coffees = Double(Int(random.uniform(1...3.99)))
        let late = random.chance(0.28)
        plan.lastCoffee = late ? Int(random.uniform(15.5 * 60...18 * 60)) / 5 * 5 : Int(random.uniform(9 * 60...13 * 60)) / 5 * 5
        plan.lateMeal = random.chance(0.24)
        plan.meditated = random.chance(0.35)
        plan.napped = random.chance(weekday >= 6 ? 0.28 : 0.05)
        plan.ill = (59...62).contains(ago)
        plan.travelling = ago == 45 || ago == 38
        plan.worn = ![97, 53, 52, 20].contains(ago)
        // The first week was recorded by a sensor without heartbeat intervals.
        plan.hasIntervals = index >= 7
        if plan.ill || plan.travelling { plan.session = nil; plan.drinks = 0 }
        if ago == 0 { plan.session = weekday == 7 ? nil : plan.session }
        return plan
    }

    // MARK: Simulation

    /// Calls `body` with each day in order.
    func forEachDay(_ body: (Int, DemoDay) async throws -> Void) async rethrows {
        var fitness = 0.0
        var fatigue = 0.0
        var debt = 40.0
        for index in 0..<dayCount {
            let ago = dayCount - 1 - index
            let day = today - ago
            let yesterday = index > 0 ? plan(index - 1) : Plan()
            let plan = plan(index)
            var random = SeededRandom(seed: seed &+ 1, stream: index)
            var result = DemoDay(day: day)

            // Physiology this morning, as a consequence of recent days.
            let hrvDrift = -0.085 * Double(yesterday.drinks) - 0.16 * fatigue - (plan.ill ? 0.30 : 0)
                - 0.0011 * debt + 0.10 * fitness + (yesterday.meditated ? 0.035 : 0)
            let rmssd = 52 * exp(hrvDrift + random.normal(0, 0.075))
            let resting = 50.5 + 1.5 * Double(yesterday.drinks) + 2.1 * fatigue + (plan.ill ? 7 : 0)
                - 1.6 * fitness + 0.012 * debt + random.normal(0, 0.8)

            // Last night.
            let lateCaffeine = yesterday.lastCoffee >= 15 * 60
            let isWeekendMorning = day.isoWeekday >= 6
            var bedtime = 23.0 * 60 + (isWeekendMorning ? 30 : 0) + Double(yesterday.drinks) * 11 + random.normal(0, 17)
            var asleep = 446 - (lateCaffeine ? 31 : 0) - Double(yesterday.drinks) * 9 + (isWeekendMorning ? 32 : 0)
                + (plan.ill ? 45 : 0) + min(debt, 150) * 0.08 + random.normal(0, 22)
            var interruptions = 3 + (yesterday.drinks > 1 ? 3 : 0) + (yesterday.lateMeal ? 1 : 0)
            if random.chance(0.07) || plan.ill { interruptions += 5; asleep -= 48 }
            if yesterday.travelling { bedtime += 95; asleep -= 70 }
            let nightZone = timeline.timeZone(at: timeline.start(of: day).addingTimeInterval(4 * 3600))
            let sleep = makeSleep(day: day, zone: nightZone, bedtime: bedtime, asleepMinutes: max(asleep, 215),
                                  interruptions: interruptions, random: &random)
            result.nightEnd = sleep.end
            if plan.worn, sleep.end <= now {
                result.sleep.append(sleep)
                addNight(sleep, resting: resting, rmssd: rmssd, hasIntervals: plan.hasIntervals, ill: plan.ill,
                         day: day, to: &result, random: &random)
            }
            debt = max(0, debt * 0.9 + 470 - asleep)

            let session = addDay(index: index, ago: ago, plan: plan, wake: sleep.end, resting: resting, rmssd: rmssd,
                                 fitness: fitness, to: &result, random: &random)
            addJournal(plan, ago: ago, fatigue: fatigue, debt: debt, to: &result, random: &random)
            fatigue = fatigue * 0.62 + session * 0.5
            fitness = min(1.2, fitness * 0.985 + session * 0.028)

            result.trim(to: now)
            try await body(index, result)
        }
    }

    // MARK: Sleep

    private func makeSleep(day: LocalDay, zone: TimeZone, bedtime: Double, asleepMinutes: Double, interruptions: Int,
                           random: inout SeededRandom) -> SleepSession {
        let start = (day - 1).start(in: zone).addingTimeInterval((bedtime * 60).rounded())
        var cursor = start
        var stages: [SleepStageInterval] = []
        func append(_ stage: SleepStage, _ minutes: Double) {
            guard minutes >= 1 else { return }
            let end = cursor.addingTimeInterval((minutes * 2).rounded() * 30)
            stages.append(.init(stage: stage, start: cursor, end: end))
            cursor = end
        }
        append(.awake, max(4, random.normal(13, 5)))
        var remaining = asleepMinutes
        var cycle = 0
        while remaining > 12 {
            let length = min(remaining, random.normal(91, 8))
            let deep = length * max(0.03, 0.30 - Double(cycle) * 0.085)
            let rem = length * min(0.36, 0.09 + Double(cycle) * 0.075)
            let core = length - deep - rem
            append(.core, core * 0.45)
            append(.deep, deep)
            append(.core, core * 0.55)
            append(.rem, rem)
            if interruptions > cycle { append(.awake, random.uniform(2...(interruptions > 5 ? 17 : 7))) }
            remaining -= length
            cycle += 1
        }
        append(.awake, max(2, random.normal(6, 3)))
        return SleepSession(id: stableID("sleep", day), start: start, end: cursor, origin: .imported, sourceID: Self.sensorID,
                            timeZoneIdentifier: zone.identifier, stages: stages, hasInBedTimes: true,
                            externalID: "demo.sleep.\(day)")
    }

    private func addNight(_ sleep: SleepSession, resting: Double, rmssd: Double, hasIntervals: Bool, ill: Bool,
                          day: LocalDay, to result: inout DemoDay, random: inout SeededRandom) {
        let total = sleep.interval.duration
        var stageIndex = 0
        var minute = sleep.start
        while minute < sleep.end {
            while stageIndex + 1 < sleep.stages.count, sleep.stages[stageIndex].end <= minute { stageIndex += 1 }
            let progress = minute.timeIntervalSince(sleep.start) / total
            // Heart rate sinks through the night and rises shortly before waking.
            let shape = 7 * pow(1 - progress, 2) + 3 * pow(progress, 6)
            let offset = switch sleep.stages[stageIndex].stage {
            case .awake: 11.0
            case .rem: 4.5
            case .deep: 1.0
            default: 1.8
            }
            append(bpm: resting + shape + offset + random.normal(0, 1.0), at: minute, to: &result)
            minute.addTimeInterval(60)
        }
        if hasIntervals {
            for slot in 1...10 {
                let at = sleep.start.addingTimeInterval(total * Double(slot) / 11)
                let level = resting + 3 + random.normal(0, 1)
                result.rr.append(intervals(from: at, minutes: 5.5, bpm: level, rmssd: rmssd * random.uniform(0.9...1.1), random: &random))
            }
        }
        let noon = sleep.end
        add(.respiratoryRate, 14.3 + (ill ? 2.1 : 0) + random.normal(0, 0.25), from: sleep.start, to: noon, result: &result)
        add(.oxygenSaturation, min(0.995, 0.968 + random.normal(0, 0.006) - (ill ? 0.012 : 0)), from: sleep.start, to: noon, result: &result)
        add(.wristTemperature, 35.4 + (ill ? 0.9 : 0) + random.normal(0, 0.12), from: sleep.start, to: noon, result: &result)
    }

    /// Beat intervals with respiratory sinus arrhythmia whose RMSSD is close to `rmssd`.
    private func intervals(from start: Date, minutes: Double, bpm: Double, rmssd: Double, random: inout SeededRandom) -> RRRun {
        let mean = 60_000 / bpm
        let breathing = 2 * Double.pi * 0.24
        // Differences of a sinusoid sampled once per beat add amplitude²·(1 − cos θ); noise supplies the rest.
        let step = breathing * mean / 1000
        let amplitude = rmssd * 0.6 / (1 - cos(step)).squareRoot()
        let noise = rmssd * 0.8 / 2.0.squareRoot()
        var values: [Float] = []
        var elapsed = 0.0
        while elapsed < minutes * 60_000 {
            let slow = 14 * sin(2 * .pi * elapsed / 1000 / 47)
            var value = mean + slow + amplitude * sin(breathing * elapsed / 1000) + random.normal(0, noise)
            if random.chance(0.002) { value *= 0.68 } // An occasional ectopic beat for the artifact filter to reject.
            let ticks = (min(max(value, 320), 1900) * 1024 / 1000).rounded()
            values.append(Float(ticks * 1000 / 1024))
            elapsed += value
        }
        return RRRun(id: random.uuid(), start: start, milliseconds: values, sourceID: Self.sensorID, origin: .simulation,
                     recordingID: random.uuid())
    }

    // MARK: Waking hours

    /// Returns the session's effect on fatigue, 0…~1.
    private func addDay(index: Int, ago: Int, plan: Plan, wake: Date, resting: Double, rmssd: Double, fitness: Double,
                        to result: inout DemoDay, random: inout SeededRandom) -> Double {
        let zone = timeline.timeZone(at: wake)
        let bed = (result.day).start(in: zone).addingTimeInterval(22.75 * 3600)
        guard bed > wake else { return 0 }

        var workoutInterval: DateInterval?
        var profile: (Double) -> Double = { _ in 0 }
        var effect = 0.0
        if let session = plan.session {
            let hour = result.day.isoWeekday >= 6 ? 9.0 : 17.6
            let start = max(wake.addingTimeInterval(3600), result.day.start(in: zone).addingTimeInterval((hour + random.uniform(-0.4...0.6)) * 3600))
            let made = makeWorkout(session, index: index, ago: ago, start: start, zone: zone, resting: resting, fitness: fitness,
                                   to: &result, random: &random)
            workoutInterval = made.interval
            profile = made.profile
            effect = made.effect
        }
        if !plan.worn { return effect }

        var gap: DateInterval?
        if ago % 5 == 2 {
            gap = DateInterval(start: wake.addingTimeInterval(random.uniform(0.6...2) * 3600), duration: random.uniform(35...75) * 60)
        } else if random.chance(0.16) {
            gap = DateInterval(start: wake.addingTimeInterval(random.uniform(4...9) * 3600), duration: random.uniform(15...110) * 60)
        }
        if let gap, workoutInterval?.intersects(gap) != true {
            result.gaps.append(.init(id: random.uuid(), start: gap.start, end: gap.end, reason: .disconnected, sourceID: Self.sensorID))
        } else { gap = nil }

        let walks = (0..<Int(random.uniform(3...6))).map { _ in
            DateInterval(start: wake.addingTimeInterval(random.uniform(0.5...14.5) * 3600), duration: random.uniform(7...24) * 60)
        }
        let nap: DateInterval? = plan.napped && ago > 0
            ? DateInterval(start: result.day.start(in: zone).addingTimeInterval(random.uniform(13.2...15) * 3600), duration: random.uniform(20...48) * 60) : nil
        if let nap, workoutInterval?.intersects(nap) != true, gap?.intersects(nap) != true {
            result.sleep.append(.init(id: stableID("nap", result.day), start: nap.start, end: nap.end, isNap: true, origin: .imported,
                                      sourceID: Self.sensorID, timeZoneIdentifier: zone.identifier,
                                      stages: [.init(stage: .asleepUnspecified, start: nap.start, end: nap.end)],
                                      externalID: "demo.nap.\(result.day)"))
        }
        let tension = plan.ill ? 9.0 : random.uniform(0...7)
        var drift = 0.0
        var minute = wake
        var steps: [Int: Double] = [:], energy: [Int: Double] = [:]
        var exertion = 0.0
        while minute < bed {
            let hours = minute.timeIntervalSince(wake) / 3600
            let hourIndex = Int(hours)
            drift = drift * 0.93 + random.normal(0, 1.5)
            var level = resting + 15 + 5 * sin((hours - 2) / 15 * .pi) + drift
            if (3...8).contains(hours) { level += tension }
            if let nap, nap.contains(minute) { level = resting + 6 + drift * 0.3 }
            if walks.contains(where: { $0.contains(minute) }) {
                level += 21
                steps[hourIndex, default: 0] += random.uniform(88...112)
                energy[hourIndex, default: 0] += 3.8
            } else if random.chance(0.25) {
                steps[hourIndex, default: 0] += random.uniform(5...45)
                energy[hourIndex, default: 0] += 0.7
            }
            if let workoutInterval, workoutInterval.contains(minute) {
                let progress = minute.timeIntervalSince(workoutInterval.start) / workoutInterval.duration
                level = profile(progress) + random.normal(0, 2)
                exertion = level - resting - 15
                energy[hourIndex, default: 0] += max(0, (level - resting) * 0.105)
                if plan.session == .easyRun || plan.session == .longRun || plan.session == .intervals { steps[hourIndex, default: 0] += 163 }
                if plan.session == .golf { steps[hourIndex, default: 0] += 58 }
            } else if exertion > 1 {
                level += exertion
                exertion *= 0.86
            }
            if gap?.contains(minute) != true { append(bpm: min(level, Self.maximumHeartRate), at: minute, to: &result) }
            minute.addTimeInterval(60)
        }
        if plan.hasIntervals {
            for hour in stride(from: 1.0, to: 14.5, by: 1) {
                let at = wake.addingTimeInterval(hour * 3600)
                let span = DateInterval(start: at, duration: 200)
                if workoutInterval?.intersects(span) == true || gap?.intersects(span) == true { continue }
                result.rr.append(intervals(from: at, minutes: 3, bpm: resting + 17 + tension * 0.6,
                                           rmssd: rmssd * (0.74 - tension * 0.022) * random.uniform(0.88...1.12), random: &random))
            }
        }
        for (hour, value) in steps.sorted(by: { $0.key < $1.key }) {
            let start = wake.addingTimeInterval(Double(hour) * 3600)
            add(.steps, value.rounded(), from: start, to: start.addingTimeInterval(3600), result: &result, source: Self.phoneID)
        }
        for (hour, value) in energy.sorted(by: { $0.key < $1.key }) {
            let start = wake.addingTimeInterval(Double(hour) * 3600)
            add(.activeEnergy, value.rounded(), from: start, to: start.addingTimeInterval(3600), result: &result, source: Self.phoneID)
        }
        if let workoutInterval { add(.exerciseMinutes, (workoutInterval.duration / 60).rounded(), from: workoutInterval.start, to: workoutInterval.end, result: &result, source: Self.phoneID) }
        if ago % 4 == 1 { add(.bodyMass, 76.8 - Double(index) * 0.012 + random.normal(0, 0.25), from: wake, to: wake, result: &result, source: Self.phoneID) }
        if ago % 7 == 3 { add(.vo2Max, 46.2 + fitness * 2.4 + random.normal(0, 0.2), from: bed, to: bed, result: &result, source: Self.phoneID) }
        if plan.meditated { add(.mindfulMinutes, 10, from: wake, to: wake.addingTimeInterval(600), result: &result, source: Self.phoneID) }
        return effect
    }

    // MARK: Workouts

    private func makeWorkout(_ session: Session, index: Int, ago: Int, start: Date, zone: TimeZone, resting: Double, fitness: Double,
                             to result: inout DemoDay, random: inout SeededRandom)
        -> (interval: DateInterval, profile: (Double) -> Double, effect: Double) {
        let reserve = Self.maximumHeartRate - resting
        func rate(_ share: Double) -> Double { resting + reserve * share }
        let activity: ActivityType, minutes: Double, effect: Double, title: String?
        var profile: (Double) -> Double
        var speed: Double?
        switch session {
        case .easyRun:
            (activity, minutes, effect, title) = (.outdoorRun, random.uniform(34...46), 0.45, "Easy run")
            profile = { rate(0.58 + 0.09 * min($0 * 6, 1) + 0.03 * $0) }
            speed = 2.72 + fitness * 0.22
        case .longRun:
            (activity, minutes, effect, title) = (.outdoorRun, random.uniform(66...92), 0.95, "Long run")
            profile = { rate(0.60 + 0.08 * min($0 * 8, 1) + 0.09 * $0) }
            speed = 2.66 + fitness * 0.2
        case .intervals:
            (activity, minutes, effect, title) = (.outdoorRun, random.uniform(42...50), 0.9, "Intervals")
            profile = { p in (0.2...0.82).contains(p) ? rate(0.74 + 0.16 * (sin(p * 58) > -0.1 ? 1 : 0)) : rate(0.60) }
            speed = 3.02 + fitness * 0.25
        case .push, .pull, .legs:
            (activity, minutes, effect, title) = (.strength, random.uniform(48...62), 0.5,
                                                  session == .push ? "Push" : (session == .pull ? "Pull" : "Legs"))
            profile = { p in rate(0.40 + 0.17 * (0.5 + 0.5 * sin(p * 88)) + 0.05 * p) }
        case .golf:
            (activity, minutes, effect, title) = (.golf, random.uniform(215...250), 0.35, nil)
            profile = { p in rate(0.28 + 0.09 * (0.5 + 0.5 * sin(p * 120))) }
            speed = 0.62
        case .mobility:
            (activity, minutes, effect, title) = (.mobility, random.uniform(18...26), 0.02, nil)
            profile = { _ in rate(0.22) }
        case .ride:
            (activity, minutes, effect, title) = (.cycling, random.uniform(55...85), 0.6, nil)
            profile = { p in rate(0.55 + 0.1 * sin(p * 21) + 0.05 * p) }
            speed = 7.2
        }
        let interval = DateInterval(start: start, duration: (minutes * 60).rounded())
        let id = stableID("workout", result.day)
        let samples = stride(from: 0.0, through: 1, by: 0.01).map(profile)
        var workout = Workout(id: id, activity: activity, title: title, start: interval.start, end: interval.end,
                              timeZoneIdentifier: zone.identifier, origin: .tracked, sourceID: Self.sensorID)
        workout.averageHeartRate = (samples.reduce(0, +) / Double(samples.count)).rounded()
        workout.maximumHeartRate = ((samples.max() ?? 0) + 3).rounded()
        workout.perceivedExertion = (3 + effect * 5.5 + random.normal(0, 0.6)).rounded()
        workout.activeEnergyKilocalories = (minutes * ((workout.averageHeartRate ?? 100) - resting) * 0.105).rounded()
        if let speed {
            let pace = speed * random.uniform(0.97...1.03)
            workout.distanceMeters = (pace * interval.duration).rounded()
            if activity != .golf, ago <= 45 {
                let route = makeRoute(interval: interval, speed: pace, random: &random)
                workout.elevationGainMeters = (minutes * 0.9).rounded()
                result.routes[id] = route
            }
        }
        result.workouts.append(workout)
        if activity == .strength { result.sets[id] = makeSets(session, workout: workout, index: index, random: &random) }
        return (interval, profile, effect)
    }

    /// An invented loop around a well-known public park reservoir. Nobody's real route.
    private func makeRoute(interval: DateInterval, speed: Double, random: inout SeededRandom) -> [RoutePoint] {
        let centre = (latitude: 40.7857, longitude: -73.9632)
        let phase = random.uniform(0...(2 * .pi))
        return stride(from: 0.0, through: interval.duration, by: 10).map { elapsed in
            let angle = phase + elapsed * speed / 395
            let wobble = 1 + 0.10 * sin(3 * angle) + 0.05 * sin(7 * angle)
            return RoutePoint(timestamp: interval.start.addingTimeInterval(elapsed),
                              latitude: centre.latitude + 0.0031 * wobble * sin(angle),
                              longitude: centre.longitude + 0.0052 * wobble * cos(angle),
                              altitude: 34 + 5 * sin(angle * 2), horizontalAccuracy: 5, speed: speed)
        }
    }

    struct Lift { let exercise: String; let start: Double; let weekly: Double; let reps: Int; let step: Double }

    static let lifts: [String: [Lift]] = [
        "push": [.init(exercise: "bench-press", start: 70, weekly: 0.9, reps: 6, step: 2.5),
                 .init(exercise: "overhead-press", start: 42.5, weekly: 0.5, reps: 6, step: 2.5),
                 .init(exercise: "incline-dumbbell-press", start: 24, weekly: 0.35, reps: 9, step: 2),
                 .init(exercise: "triceps-pushdown", start: 25, weekly: 0.4, reps: 12, step: 2.5)],
        "pull": [.init(exercise: "deadlift", start: 110, weekly: 1.6, reps: 5, step: 5),
                 .init(exercise: "barbell-row", start: 60, weekly: 0.7, reps: 8, step: 2.5),
                 .init(exercise: "lat-pulldown", start: 55, weekly: 0.6, reps: 10, step: 5),
                 .init(exercise: "dumbbell-curl", start: 12, weekly: 0.2, reps: 10, step: 1)],
        "legs": [.init(exercise: "back-squat", start: 90, weekly: 1.5, reps: 5, step: 2.5),
                 .init(exercise: "romanian-deadlift", start: 75, weekly: 1.0, reps: 8, step: 5),
                 .init(exercise: "leg-press", start: 140, weekly: 2.2, reps: 10, step: 10),
                 .init(exercise: "standing-calf-raise", start: 60, weekly: 0.8, reps: 12, step: 5)],
    ]

    private func makeSets(_ session: Session, workout: Workout, index: Int, random: inout SeededRandom) -> [ExerciseSet] {
        let lifts = Self.lifts[session == .push ? "push" : (session == .pull ? "pull" : "legs")] ?? []
        var sets: [ExerciseSet] = []
        var clock = workout.start.addingTimeInterval(240)
        for (order, lift) in lifts.enumerated() {
            let working = ((lift.start + lift.weekly * Double(index) / 7) / lift.step).rounded(.down) * lift.step
            var position = 0
            func append(_ kind: SetKind, _ weight: Double, _ reps: Int, rpe: Double?) {
                sets.append(.init(id: random.uuid(), workoutID: workout.id, exerciseID: lift.exercise, exerciseOrder: order, setOrder: position,
                                  supersetGroup: order >= 2 ? 1 : nil, kind: kind, reps: reps, weightKilograms: weight, rpe: rpe,
                                  completedAt: min(clock, workout.end)))
                position += 1
                clock.addTimeInterval(random.uniform(125...190))
            }
            if order == 0 {
                append(.warmup, (working * 0.5 / lift.step).rounded() * lift.step, 8, rpe: nil)
                append(.warmup, (working * 0.75 / lift.step).rounded() * lift.step, 4, rpe: nil)
            }
            for set in 0..<3 {
                let reps = max(3, lift.reps + (random.chance(0.35) ? 1 : 0) - (set == 2 && random.chance(0.4) ? 1 : 0))
                append(.working, working, reps, rpe: min(10, 7 + Double(set) * 0.5 + (random.chance(0.3) ? 0.5 : 0)))
            }
        }
        return sets
    }

    // MARK: Journal

    private func addJournal(_ plan: Plan, ago: Int, fatigue: Double, debt: Double, to result: inout DemoDay, random: inout SeededRandom) {
        let day = result.day
        let zone = timeline.timeZone(at: timeline.start(of: day).addingTimeInterval(12 * 3600))
        func answer(_ id: String, _ value: JournalValue, hour: Double) {
            result.answers.append(.init(day: day, questionID: id, value: value, updatedAt: day.start(in: zone).addingTimeInterval(hour * 3600)))
        }
        // Journalling is a habit too: some days are skipped.
        if !random.chance(0.12) {
            answer("mood", .rating(min(5, max(1, Int((3.9 - fatigue * 0.7 - (plan.ill ? 1.6 : 0) + random.normal(0, 0.6)).rounded())))), hour: 7.6)
            answer("soreness", .rating(min(5, max(1, Int((1.4 + fatigue * 1.9 + random.normal(0, 0.4)).rounded())))), hour: 7.6)
            answer("illness", .yesNo(plan.ill), hour: 7.6)
        }
        guard ago > 0, !random.chance(0.14) else { return }
        answer("alcohol", .yesNo(plan.drinks > 0), hour: 22.2)
        answer("caffeine", .number(plan.coffees), hour: 22.2)
        answer("late-caffeine", .time(minutes: plan.lastCoffee), hour: 22.2)
        answer("late-meal", .yesNo(plan.lateMeal), hour: 22.2)
        answer("meditation", .yesNo(plan.meditated), hour: 22.2)
        answer("stress", .rating(min(5, max(1, Int(random.normal(2.7, 0.9).rounded())))), hour: 22.2)
        answer("travel", .yesNo(plan.travelling), hour: 22.2)
        if plan.travelling { answer("note", .text("Long flight today. Slept badly on the plane."), hour: 22.2) }
    }

    // MARK: Helpers

    private func append(bpm: Double, at date: Date, to result: inout DemoDay) {
        result.heartRate.append(.init(timestamp: date, bpm: bpm.rounded(), sourceID: Self.sensorID, contact: .detected, origin: .simulation))
    }

    private func add(_ kind: QuantityKind, _ value: Double, from start: Date, to end: Date, result: inout DemoDay, source: SourceID = sensorID) {
        result.quantities.append(.init(id: stableID("\(kind.rawValue).\(Int(start.timeIntervalSince1970))", result.day), kind: kind, start: start, end: end,
                                       value: value, sourceID: source, origin: .simulation,
                                       externalID: "demo.\(kind.rawValue).\(Int(start.timeIntervalSince1970))"))
    }

    private func stableID(_ name: String, _ day: LocalDay) -> UUID {
        // FNV-1a, because `Hasher` is randomly seeded per launch.
        let hash = "\(name).\(day)".utf8.reduce(UInt64(0xcbf2_9ce4_8422_2325)) { ($0 ^ UInt64($1)) &* 0x100_0000_01b3 }
        var random = SeededRandom(seed: seed ^ hash)
        return random.uuid()
    }
}

extension SeededRandom {
    mutating func uuid() -> UUID {
        let a = next(), b = next()
        func byte(_ value: UInt64, _ index: Int) -> UInt8 { UInt8(truncatingIfNeeded: value >> (UInt64(index) * 8)) }
        return UUID(uuid: (byte(a, 0), byte(a, 1), byte(a, 2), byte(a, 3), byte(a, 4), byte(a, 5), (byte(a, 6) & 0x0F) | 0x40, byte(a, 7),
                           (byte(b, 0) & 0x3F) | 0x80, byte(b, 1), byte(b, 2), byte(b, 3), byte(b, 4), byte(b, 5), byte(b, 6), byte(b, 7)))
    }
}

private extension DemoDay {
    /// Nothing may come from the future: today is only recorded up to now.
    mutating func trim(to now: Date) {
        heartRate.removeAll { $0.timestamp > now }
        rr.removeAll { $0.end > now }
        quantities.removeAll { $0.start > now }
        for index in quantities.indices where quantities[index].end > now { quantities[index].end = now }
        sleep.removeAll { $0.end > now }
        let unfinished = Set(workouts.filter { $0.end > now }.map(\.id))
        workouts.removeAll { unfinished.contains($0.id) }
        for id in unfinished { sets[id] = nil; routes[id] = nil }
        answers.removeAll { $0.updatedAt > now }
        gaps.removeAll { $0.end > now }
    }
}
