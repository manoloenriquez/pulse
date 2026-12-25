import Foundation

public enum ActivityType: String, Sendable, Codable, CaseIterable, Hashable, Identifiable {
    // On foot
    case outdoorRun, indoorRun, trailRun, walk, hiking
    // Cycling
    case cycling, indoorCycling, mountainBiking
    // Gym
    case strength, crossTraining, hiit, rowing, elliptical, stairClimbing, jumpRope, cardio
    // Snow and ice
    case downhillSkiing, snowboarding, crossCountrySkiing, skating
    // Water
    case swimming, openWaterSwimming, paddling, paddleboarding, surfing
    // Racket
    case tennis, padel, pickleball, badminton, squash, tableTennis
    // Sports
    case soccer, basketball, volleyball, golf, climbing, boxing, martialArts
    // Body and mind
    case yoga, pilates, mobility, dance
    case custom

    public var id: String { rawValue }

    /// An activity added by a newer version reads as a custom one instead of making the workout unreadable.
    public init(from decoder: any Decoder) throws {
        self = Self(rawValue: try decoder.singleValueContainer().decode(String.self)) ?? .custom
    }
}

/// How a sport is grouped when choosing one.
public enum ActivityGroup: String, Sendable, CaseIterable, Hashable, Identifiable {
    case onFoot, cycling, gym, snow, water, racket, sports, bodyAndMind, other

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .onFoot: "Running and walking"
        case .cycling: "Cycling"
        case .gym: "Gym"
        case .snow: "Snow and ice"
        case .water: "Water"
        case .racket: "Racket sports"
        case .sports: "Other sports"
        case .bodyAndMind: "Body and mind"
        case .other: "Something else"
        }
    }
}

/// How fast something was, in the form people of that sport use.
public enum RateStyle: Sendable, Hashable {
    /// Time per kilometre or mile.
    case pace
    /// Distance per hour.
    case speed
    /// Time per 100 metres or yards.
    case per100
    /// Time per 500 metres, on rowing machines and in boats everywhere.
    case per500
}

/// What matters for one activity. Screens, tracking and Apple Health read this instead of listing activities themselves.
public struct ActivityProfile: Sendable, Hashable {
    public var title: String
    public var symbolName: String
    public var group: ActivityGroup
    /// Records a line on the map.
    public var tracksRoute = false
    /// A distance makes sense, measured or typed in.
    public var hasDistance = false
    public var rate: RateStyle?
    /// Metres per second no one reaches, and the shortest movement that counts, in metres.
    public var maximumSpeed = 12.0
    public var minimumStep = 4.0
    /// Values to offer besides time, heart rate, energy and distance. In the order they are shown.
    public var metrics: [WorkoutMetric] = []
    /// Two records of one workout share this, also when one source is less precise about the kind.
    public var family: String

    /// Going down is the sport and lifts are not.
    public var isDownhill: Bool { family == "snow" }
    /// The iPhone's motion sensor counts the steps.
    public var countsSteps: Bool { metrics.contains(.steps) }
}

extension ActivityType {
    public var title: String { profile.title }
    public var symbolName: String { profile.symbolName }
    public var supportsRoute: Bool { profile.tracksRoute }
    public var family: String { profile.family }

    /// Swimming cannot be tracked live: Bluetooth and GPS do not work under water.
    public var supportsLiveTracking: Bool { family != "swimming" }

    public var profile: ActivityProfile {
        func make(_ title: String, _ symbol: String, _ group: ActivityGroup, family: String? = nil,
                  _ metrics: [WorkoutMetric] = [], _ change: (inout ActivityProfile) -> Void = { _ in }) -> ActivityProfile {
            var profile = ActivityProfile(title: title, symbolName: symbol, group: group, metrics: metrics, family: family ?? rawValue)
            change(&profile)
            return profile
        }
        /// A route outdoors, a typed distance indoors.
        func moving(_ rate: RateStyle, route: Bool = true, maximumSpeed: Double = 12, minimumStep: Double = 4) -> (inout ActivityProfile) -> Void {
            {
                $0.rate = rate
                $0.hasDistance = true
                $0.tracksRoute = route
                $0.maximumSpeed = maximumSpeed
                $0.minimumStep = minimumStep
            }
        }
        let swim: [WorkoutMetric] = [.lengths, .poolLength, .strokes]
        let snow: [WorkoutMetric] = [.runs, .elevationLoss, .maximumSpeed, .descentTime, .liftTime]

        return switch self {
        case .outdoorRun: make("Outdoor run", "figure.run", .onFoot, family: "run", [.steps, .averageCadence, .averagePower], moving(.pace))
        case .indoorRun: make("Indoor run", "figure.run.treadmill", .onFoot, family: "run", [.steps, .averageCadence], moving(.pace, route: false))
        case .trailRun: make("Trail run", "mountain.2", .onFoot, family: "run", [.steps, .averageCadence, .elevationLoss], moving(.pace))
        case .walk: make("Walk", "figure.walk", .onFoot, [.steps, .averageCadence], moving(.pace, maximumSpeed: 7))
        case .hiking: make("Hike", "figure.hiking", .onFoot, [.steps, .elevationLoss], moving(.pace, maximumSpeed: 7))

        case .cycling:
            make("Cycling", "figure.outdoor.cycle", .cycling, family: "cycling", [.averagePower, .cyclingCadence, .maximumSpeed],
                 moving(.speed, maximumSpeed: 32, minimumStep: 8))
        case .indoorCycling:
            make("Indoor cycling", "figure.indoor.cycle", .cycling, family: "cycling", [.averagePower, .cyclingCadence], moving(.speed, route: false))
        case .mountainBiking:
            make("Mountain biking", "bicycle", .cycling, family: "cycling", [.elevationLoss, .maximumSpeed, .averagePower, .cyclingCadence],
                 moving(.speed, maximumSpeed: 28, minimumStep: 6))

        case .strength: make("Strength", "dumbbell", .gym)
        case .crossTraining: make("Cross training", "figure.cross.training", .gym, [.rounds])
        case .hiit: make("HIIT", "figure.highintensity.intervaltraining", .gym, [.rounds])
        case .rowing: make("Rowing", "figure.rower", .gym, [.strokeRate, .averagePower, .strokes], moving(.per500, route: false))
        case .elliptical: make("Elliptical", "figure.elliptical", .gym, [.averageCadence, .averagePower]) { $0.hasDistance = true }
        case .stairClimbing: make("Stair climber", "figure.stair.stepper", .gym, [.floors, .averageCadence])
        case .jumpRope: make("Jump rope", "figure.jumprope", .gym, [.jumps])
        case .cardio: make("Cardio", "figure.mixed.cardio", .gym) { $0.hasDistance = true }

        // Downhill skiers reach 45 m/s in a race and lifts are far slower, so this only stops errors of the position.
        case .downhillSkiing: make("Skiing", "figure.skiing.downhill", .snow, family: "snow", snow, moving(.speed, maximumSpeed: 45, minimumStep: 6))
        case .snowboarding: make("Snowboarding", "figure.snowboarding", .snow, family: "snow", snow, moving(.speed, maximumSpeed: 45, minimumStep: 6))
        case .crossCountrySkiing:
            make("Cross-country skiing", "figure.skiing.crosscountry", .snow, [.elevationLoss, .maximumSpeed], moving(.pace, maximumSpeed: 20, minimumStep: 5))
        case .skating: make("Skating", "figure.skating", .snow, [.laps, .maximumSpeed], moving(.speed, maximumSpeed: 18, minimumStep: 6))

        case .swimming: make("Swim", "figure.pool.swim", .water, family: "swimming", swim, moving(.per100, route: false))
        case .openWaterSwimming: make("Open water swim", "figure.open.water.swim", .water, family: "swimming", [.strokes], moving(.per100, route: false))
        case .paddling: make("Kayak or canoe", "oar.2.crossed", .water, [.strokes, .maximumSpeed], moving(.speed, minimumStep: 6))
        case .paddleboarding: make("Paddleboarding", "water.waves", .water, [.strokes], moving(.speed, maximumSpeed: 8, minimumStep: 6))
        case .surfing: make("Surfing", "figure.surfing", .water, [.waves])

        case .tennis: make("Tennis", "figure.tennis", .racket, [.setsWon, .setsLost])
        case .padel: make("Padel", "tennis.racket", .racket, [.setsWon, .setsLost])
        case .pickleball: make("Pickleball", "figure.pickleball", .racket, [.gamesWon, .gamesLost])
        case .badminton: make("Badminton", "figure.badminton", .racket, [.gamesWon, .gamesLost])
        case .squash: make("Squash", "figure.squash", .racket, [.gamesWon, .gamesLost])
        case .tableTennis: make("Table tennis", "figure.table.tennis", .racket, [.gamesWon, .gamesLost])

        case .soccer: make("Soccer", "figure.soccer", .sports, [.goals]) { $0.hasDistance = true }
        case .basketball: make("Basketball", "figure.basketball", .sports, [.points])
        case .volleyball: make("Volleyball", "figure.volleyball", .sports, [.setsWon, .setsLost])
        case .golf: make("Golf", "figure.golf", .sports, [.holes, .golfStrokes, .steps]) {
            $0.tracksRoute = true
            $0.hasDistance = true
            $0.minimumStep = 5
        }
        case .climbing: make("Climbing", "figure.climbing", .sports, [.routesClimbed])
        case .boxing: make("Boxing", "figure.boxing", .sports, [.rounds])
        case .martialArts: make("Martial arts", "figure.martial.arts", .sports, [.rounds])

        case .yoga: make("Yoga", "figure.yoga", .bodyAndMind)
        case .pilates: make("Pilates", "figure.pilates", .bodyAndMind)
        case .mobility: make("Mobility", "figure.flexibility", .bodyAndMind)
        case .dance: make("Dance", "figure.dance", .bodyAndMind)
        case .custom: make("Custom", "figure.cooldown", .other) { $0.hasDistance = true }
        }
    }

    /// What the first version of Pulse stored for a workout that Apple Health reports as this activity.
    var firstVersionImport: ActivityType {
        switch self {
        case .indoorCycling, .mountainBiking: .cycling
        case .openWaterSwimming: .swimming
        case .trailRun: .outdoorRun
        case .rowing, .elliptical, .stairClimbing, .crossTraining: .cardio
        case .outdoorRun, .indoorRun, .walk, .hiking, .cycling, .strength, .hiit, .cardio, .swimming, .golf, .yoga, .mobility: self
        default: .custom
        }
    }
}

/// A value that belongs to some activities only. Stored by raw value, so a case may be renamed but never its raw value.
public enum WorkoutMetric: String, Sendable, CaseIterable, Hashable, Identifiable {
    case steps, averageCadence, cyclingCadence, strokeRate, averagePower, maximumSpeed
    case elevationLoss, runs, descentTime, liftTime
    case laps, lengths, poolLength, strokes, floors, rounds, jumps, waves
    case setsWon, setsLost, gamesWon, gamesLost, goals, points, golfStrokes, holes, routesClimbed

    public enum Unit: Sendable, Hashable {
        case count, stepsPerMinute, revolutionsPerMinute, strokesPerMinute, watts
        case metersPerSecond, elevation, poolMeters, seconds
    }

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .steps: "Steps"
        case .averageCadence, .cyclingCadence: "Average cadence"
        case .strokeRate: "Stroke rate"
        case .averagePower: "Average power"
        case .maximumSpeed: "Top speed"
        case .elevationLoss: "Descent"
        case .runs: "Runs"
        case .descentTime: "Time downhill"
        case .liftTime: "Time on lifts"
        case .laps: "Laps"
        case .lengths: "Lengths"
        case .poolLength: "Pool length"
        case .strokes: "Strokes"
        case .floors: "Floors"
        case .rounds: "Rounds"
        case .jumps: "Jumps"
        case .waves: "Waves"
        case .setsWon: "Sets won"
        case .setsLost: "Sets lost"
        case .gamesWon: "Games won"
        case .gamesLost: "Games lost"
        case .goals: "Goals"
        case .points: "Points"
        case .golfStrokes: "Strokes"
        case .holes: "Holes"
        case .routesClimbed: "Routes climbed"
        }
    }

    public var unit: Unit {
        switch self {
        case .averageCadence: .stepsPerMinute
        case .cyclingCadence: .revolutionsPerMinute
        case .strokeRate: .strokesPerMinute
        case .averagePower: .watts
        case .maximumSpeed: .metersPerSecond
        case .elevationLoss: .elevation
        case .poolLength: .poolMeters
        case .descentTime, .liftTime: .seconds
        default: .count
        }
    }

    /// Worked out from a recording. Nobody types this in.
    public var isMeasured: Bool { unit == .seconds }

    /// Zero is a result, such as no goals, and not a missing measurement.
    public var allowsZero: Bool {
        switch self {
        case .setsWon, .setsLost, .gamesWon, .gamesLost, .goals, .points: true
        default: false
        }
    }
}
