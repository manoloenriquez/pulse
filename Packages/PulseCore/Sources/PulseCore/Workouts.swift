import Foundation

public enum ActivityType: String, Sendable, Codable, CaseIterable, Hashable, Identifiable {
    case strength, outdoorRun, indoorRun, walk, cycling, hiking, golf, swimming, hiit, mobility, yoga, cardio, custom

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .strength: "Strength"
        case .outdoorRun: "Outdoor run"
        case .indoorRun: "Indoor run"
        case .walk: "Walk"
        case .cycling: "Cycling"
        case .hiking: "Hike"
        case .golf: "Golf"
        case .swimming: "Swim"
        case .hiit: "HIIT"
        case .mobility: "Mobility"
        case .yoga: "Yoga"
        case .cardio: "Cardio"
        case .custom: "Custom"
        }
    }

    public var symbolName: String {
        switch self {
        case .strength: "dumbbell"
        case .outdoorRun: "figure.run"
        case .indoorRun: "figure.run.treadmill"
        case .walk: "figure.walk"
        case .cycling: "figure.outdoor.cycle"
        case .hiking: "figure.hiking"
        case .golf: "figure.golf"
        case .swimming: "figure.pool.swim"
        case .hiit: "figure.highintensity.intervaltraining"
        case .mobility: "figure.flexibility"
        case .yoga: "figure.yoga"
        case .cardio: "figure.mixed.cardio"
        case .custom: "figure.cooldown"
        }
    }

    public var supportsRoute: Bool {
        switch self {
        case .outdoorRun, .walk, .cycling, .hiking, .golf: true
        default: false
        }
    }

    /// Swimming cannot be tracked live: Bluetooth and GPS do not work under water.
    public var supportsLiveTracking: Bool { self != .swimming }
    public var usesPace: Bool { self == .outdoorRun || self == .indoorRun || self == .walk || self == .hiking }
}

public enum WorkoutOrigin: String, Sendable, Codable, Hashable { case tracked, manual, imported }

public struct Workout: Hashable, Sendable, Codable, Identifiable {
    public let id: UUID
    public var activity: ActivityType
    /// User-supplied name; falls back to the activity title.
    public var title: String?
    public var start: Date
    public var end: Date
    public var timeZoneIdentifier: String
    public var pauses: [DateInterval]
    public var origin: WorkoutOrigin
    public var sourceID: SourceID
    public var distanceMeters: Double?
    public var activeEnergyKilocalories: Double?
    public var elevationGainMeters: Double?
    public var averageHeartRate: Double?
    public var maximumHeartRate: Double?
    /// Session RPE, 1–10 (Borg CR10).
    public var perceivedExertion: Double?
    public var notes: String?
    public var externalID: String?
    /// UUID of the HealthKit workout PULSE wrote for this record, used to avoid importing it back.
    public var exportedHealthKitID: String?

    public init(id: UUID = UUID(), activity: ActivityType, title: String? = nil, start: Date, end: Date,
                timeZoneIdentifier: String, pauses: [DateInterval] = [], origin: WorkoutOrigin, sourceID: SourceID,
                distanceMeters: Double? = nil, activeEnergyKilocalories: Double? = nil,
                elevationGainMeters: Double? = nil, averageHeartRate: Double? = nil, maximumHeartRate: Double? = nil,
                perceivedExertion: Double? = nil, notes: String? = nil, externalID: String? = nil,
                exportedHealthKitID: String? = nil) {
        self.id = id
        self.activity = activity
        self.title = title
        self.start = start
        self.end = end
        self.timeZoneIdentifier = timeZoneIdentifier
        self.pauses = pauses
        self.origin = origin
        self.sourceID = sourceID
        self.distanceMeters = distanceMeters
        self.activeEnergyKilocalories = activeEnergyKilocalories
        self.elevationGainMeters = elevationGainMeters
        self.averageHeartRate = averageHeartRate
        self.maximumHeartRate = maximumHeartRate
        self.perceivedExertion = perceivedExertion
        self.notes = notes
        self.externalID = externalID
        self.exportedHealthKitID = exportedHealthKitID
    }

    public var displayTitle: String { title.flatMap { $0.isEmpty ? nil : $0 } ?? activity.title }
    public var interval: DateInterval { DateInterval(start: start, end: max(start, end)) }
    public var elapsedDuration: TimeInterval { interval.duration }
    public var activeDuration: TimeInterval {
        max(0, elapsedDuration - pauses.reduce(0) { $0 + $1.duration })
    }
}

public struct RoutePoint: Hashable, Sendable, Codable {
    public var timestamp: Date
    public var latitude: Double
    public var longitude: Double
    public var altitude: Double?
    public var horizontalAccuracy: Double
    public var speed: Double?

    public init(timestamp: Date, latitude: Double, longitude: Double, altitude: Double? = nil,
                horizontalAccuracy: Double, speed: Double? = nil) {
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.horizontalAccuracy = horizontalAccuracy
        self.speed = speed
    }
}

// MARK: - Strength

public enum MuscleGroup: String, Sendable, Codable, CaseIterable, Hashable, Identifiable {
    case chest, back, shoulders, biceps, triceps, forearms, core, quadriceps, hamstrings, glutes, calves
    public var id: String { rawValue }
    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

public enum Equipment: String, Sendable, Codable, CaseIterable, Hashable, Identifiable {
    case barbell, dumbbell, kettlebell, machine, cable, bodyweight, band, other
    public var id: String { rawValue }
    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }
}

public struct Exercise: Hashable, Sendable, Codable, Identifiable {
    /// Built-in exercises use a readable slug; custom ones use `custom.<uuid>`.
    public let id: String
    public var name: String
    public var primaryMuscles: [MuscleGroup]
    public var secondaryMuscles: [MuscleGroup]
    public var equipment: Equipment
    public var cue: String?
    public var isCustom: Bool
    public var isArchived: Bool

    public init(id: String, name: String, primaryMuscles: [MuscleGroup], secondaryMuscles: [MuscleGroup] = [],
                equipment: Equipment, cue: String? = nil, isCustom: Bool = false, isArchived: Bool = false) {
        self.id = id
        self.name = name
        self.primaryMuscles = primaryMuscles
        self.secondaryMuscles = secondaryMuscles
        self.equipment = equipment
        self.cue = cue
        self.isCustom = isCustom
        self.isArchived = isArchived
    }
}

public enum SetKind: String, Sendable, Codable, CaseIterable, Hashable { case warmup, working }

public struct ExerciseSet: Hashable, Sendable, Codable, Identifiable {
    public let id: UUID
    public var workoutID: UUID
    public var exerciseID: String
    /// Position of the exercise within the workout; the same exercise may appear twice.
    public var exerciseOrder: Int
    public var setOrder: Int
    /// Exercises sharing a value are performed as one superset.
    public var supersetGroup: Int?
    public var kind: SetKind
    public var reps: Int?
    /// Load moved, excluding body weight. `nil` for unloaded bodyweight work.
    public var weightKilograms: Double?
    public var rpe: Double?
    public var repsInReserve: Int?
    public var completedAt: Date?

    public init(id: UUID = UUID(), workoutID: UUID, exerciseID: String, exerciseOrder: Int, setOrder: Int,
                supersetGroup: Int? = nil, kind: SetKind = .working, reps: Int? = nil, weightKilograms: Double? = nil,
                rpe: Double? = nil, repsInReserve: Int? = nil, completedAt: Date? = nil) {
        self.id = id
        self.workoutID = workoutID
        self.exerciseID = exerciseID
        self.exerciseOrder = exerciseOrder
        self.setOrder = setOrder
        self.supersetGroup = supersetGroup
        self.kind = kind
        self.reps = reps
        self.weightKilograms = weightKilograms
        self.rpe = rpe
        self.repsInReserve = repsInReserve
        self.completedAt = completedAt
    }

    public var isCompleted: Bool { completedAt != nil }
}

public struct WorkoutTemplate: Hashable, Sendable, Codable, Identifiable {
    public struct Entry: Hashable, Sendable, Codable, Identifiable {
        public let id: UUID
        public var exerciseID: String
        public var supersetGroup: Int?
        public var warmupSets: Int
        public var workingSets: Int
        public var targetReps: Int?
        public var targetWeightKilograms: Double?
        public var restSeconds: Int

        public init(id: UUID = UUID(), exerciseID: String, supersetGroup: Int? = nil, warmupSets: Int = 0,
                    workingSets: Int = 3, targetReps: Int? = nil, targetWeightKilograms: Double? = nil,
                    restSeconds: Int = 120) {
            self.id = id
            self.exerciseID = exerciseID
            self.supersetGroup = supersetGroup
            self.warmupSets = warmupSets
            self.workingSets = workingSets
            self.targetReps = targetReps
            self.targetWeightKilograms = targetWeightKilograms
            self.restSeconds = restSeconds
        }
    }

    public let id: UUID
    public var name: String
    public var entries: [Entry]
    public var updatedAt: Date

    public init(id: UUID = UUID(), name: String, entries: [Entry], updatedAt: Date = Date()) {
        self.id = id
        self.name = name
        self.entries = entries
        self.updatedAt = updatedAt
    }
}
