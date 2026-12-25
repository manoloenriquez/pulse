import HealthKit
import PulseCore

// How Pulse's activities and those of Apple Health correspond. Used on the iPhone and on the watch.

nonisolated extension ActivityType {
    /// Where Apple Health keeps the distance of this activity. `nil` when it has no place for it.
    var healthDistance: HKQuantityTypeIdentifier? {
        switch self {
        case .outdoorRun, .indoorRun, .trailRun, .walk, .hiking: .distanceWalkingRunning
        case .cycling, .indoorCycling, .mountainBiking: .distanceCycling
        case .swimming, .openWaterSwimming: .distanceSwimming
        case .downhillSkiing, .snowboarding: .distanceDownhillSnowSports
        case .crossCountrySkiing: .distanceCrossCountrySkiing
        case .skating: .distanceSkatingSports
        case .paddling, .paddleboarding: .distancePaddleSports
        case .rowing: .distanceRowing
        default: nil
        }
    }

    var healthActivity: HKWorkoutActivityType {
        switch self {
        case .strength: .traditionalStrengthTraining
        case .outdoorRun, .indoorRun, .trailRun: .running
        case .walk: .walking
        case .cycling, .indoorCycling, .mountainBiking: .cycling
        case .hiking: .hiking
        case .golf: .golf
        case .swimming, .openWaterSwimming: .swimming
        case .hiit: .highIntensityIntervalTraining
        case .crossTraining: .crossTraining
        case .rowing: .rowing
        case .elliptical: .elliptical
        case .stairClimbing: .stairClimbing
        case .jumpRope: .jumpRope
        case .downhillSkiing: .downhillSkiing
        case .snowboarding: .snowboarding
        case .crossCountrySkiing: .crossCountrySkiing
        case .skating: .skatingSports
        case .paddling, .paddleboarding: .paddleSports
        case .surfing: .surfingSports
        case .tennis: .tennis
        case .pickleball: .pickleball
        case .badminton: .badminton
        case .squash: .squash
        case .tableTennis: .tableTennis
        case .soccer: .soccer
        case .basketball: .basketball
        case .volleyball: .volleyball
        case .climbing: .climbing
        case .boxing: .boxing
        case .martialArts: .martialArts
        case .pilates: .pilates
        case .dance: .socialDance
        case .mobility: .flexibility
        case .yoga: .yoga
        case .cardio: .mixedCardio
        case .padel, .custom: .other
        }
    }
}

nonisolated extension HKWorkoutActivityType {
    var activity: ActivityType {
        switch self {
        case .traditionalStrengthTraining, .functionalStrengthTraining, .coreTraining: .strength
        case .running: .outdoorRun
        case .walking: .walk
        case .cycling: .cycling
        case .hiking: .hiking
        case .golf: .golf
        case .swimming: .swimming
        case .highIntensityIntervalTraining: .hiit
        case .flexibility, .cooldown, .preparationAndRecovery: .mobility
        case .yoga: .yoga
        case .pilates: .pilates
        case .socialDance, .cardioDance, .dance, .danceInspiredTraining: .dance
        case .mixedCardio, .mixedMetabolicCardioTraining: .cardio
        case .crossTraining: .crossTraining
        case .rowing: .rowing
        case .elliptical: .elliptical
        case .stairClimbing, .stairs: .stairClimbing
        case .jumpRope: .jumpRope
        case .downhillSkiing: .downhillSkiing
        case .snowboarding: .snowboarding
        case .crossCountrySkiing: .crossCountrySkiing
        case .skatingSports: .skating
        case .paddleSports: .paddling
        case .surfingSports: .surfing
        case .tennis: .tennis
        case .pickleball: .pickleball
        case .badminton: .badminton
        case .squash: .squash
        case .tableTennis: .tableTennis
        case .soccer: .soccer
        case .basketball: .basketball
        case .volleyball: .volleyball
        case .climbing: .climbing
        case .boxing: .boxing
        case .kickboxing, .martialArts, .wrestling: .martialArts
        default: .custom
        }
    }
}

nonisolated extension HKWorkoutConfiguration {
    /// What Apple Health needs to know before a workout begins.
    convenience init(_ activity: ActivityType) {
        self.init()
        activityType = activity.healthActivity
        if [.indoorRun, .indoorCycling].contains(activity) { locationType = .indoor }
        if activity.supportsRoute { locationType = .outdoor }
    }

    var activity: ActivityType {
        switch activityType.activity {
        case .outdoorRun where locationType == .indoor: .indoorRun
        case .cycling where locationType == .indoor: .indoorCycling
        case let activity: activity
        }
    }
}

nonisolated enum PulseMetadata {
    /// Which of Pulse's activities a workout was, where Apple Health has only a wider one, such as trail running.
    static let activity = "PulseActivity"
    /// The iPhone's own record of the same workout. That iPhone does not import this one.
    static let workoutID = "PulseWorkoutID"
}

nonisolated extension ActivityType {
    /// Swims need the water lock and length detection, which Apple's own Workout app does well. They arrive through Apple Health.
    var runsOnWatch: Bool { supportsLiveTracking && family != "swimming" }
}
