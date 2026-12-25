import Foundation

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
    /// UUID of the HealthKit workout Pulse wrote for this record, used to avoid importing it back.
    public var exportedHealthKitID: String?
    /// Values that only some activities have. Read and write them through the subscript.
    public private(set) var details: [String: Double]?
    /// What the source called this workout when it was last read. Tells a choice the user made here from the source's own.
    /// `nil` for workouts from this device and for imports stored before this was kept.
    public var importedActivity: ActivityType?
    public var importedTitle: String?
    /// The file that filled in what this record was missing.
    public var fileSourceID: SourceID?

    public init(id: UUID = UUID(), activity: ActivityType, title: String? = nil, start: Date, end: Date,
                timeZoneIdentifier: String, pauses: [DateInterval] = [], origin: WorkoutOrigin, sourceID: SourceID,
                distanceMeters: Double? = nil, activeEnergyKilocalories: Double? = nil,
                elevationGainMeters: Double? = nil, averageHeartRate: Double? = nil, maximumHeartRate: Double? = nil,
                perceivedExertion: Double? = nil, notes: String? = nil, externalID: String? = nil,
                exportedHealthKitID: String? = nil, details: [WorkoutMetric: Double] = [:],
                importedActivity: ActivityType? = nil, importedTitle: String? = nil, fileSourceID: SourceID? = nil) {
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
        self.importedActivity = importedActivity
        self.importedTitle = importedTitle
        self.fileSourceID = fileSourceID
        for (metric, value) in details { self[metric] = value }
    }

    /// Seconds per metre while moving in the sport's own way: on the slopes only the way down counts.
    /// A few metres in a whole workout say nothing about speed.
    public var averageRate: Double? {
        guard let distanceMeters, distanceMeters >= 10, activity.profile.rate != nil else { return nil }
        let time = activity.profile.isDownhill ? self[.descentTime] : activeDuration
        return time.flatMap { $0 > 0 ? $0 / distanceMeters : nil }
    }

    /// `nil` when it was not measured or entered. Never zero instead.
    public subscript(metric: WorkoutMetric) -> Double? {
        get { details?[metric.rawValue] }
        set {
            var values = details ?? [:]
            values[metric.rawValue] = newValue.flatMap { $0.isFinite ? $0 : nil }
            details = values.isEmpty ? nil : values
        }
    }

    /// Takes over what `other` measured and this record lacks. What is already here stays.
    public mutating func fillGaps(from other: Workout) {
        distanceMeters = distanceMeters ?? other.distanceMeters
        activeEnergyKilocalories = activeEnergyKilocalories ?? other.activeEnergyKilocalories
        elevationGainMeters = elevationGainMeters ?? other.elevationGainMeters
        averageHeartRate = averageHeartRate ?? other.averageHeartRate
        maximumHeartRate = maximumHeartRate ?? other.maximumHeartRate
        perceivedExertion = perceivedExertion ?? other.perceivedExertion
        notes = notes ?? other.notes
        if let values = other.details { details = (details ?? [:]).merging(values) { own, _ in own } }
    }

    /// For an import that was read again: `stored` is what Pulse has, this is what the source says now. What the user changed
    /// stays, times and measurements follow the source, and a value the source no longer gives is kept.
    public mutating func keepEdits(of stored: Workout) {
        (importedActivity, importedTitle) = (activity, title)
        let isAutomatic: (activity: Bool, title: Bool)
        if let was = stored.importedActivity {
            isAutomatic = (stored.activity == was, stored.title == stored.importedTitle)
        } else {
            // Stored by the first version, which kept no note of what the source said. What it chose by itself is known:
            // it named only workouts of a kind it did not have.
            let names: Set = ["Other workout", "Basketball", "Tennis", "Soccer", "Pilates", "Boxing", "Pickleball"]
            let named = stored.activity == .custom && stored.title.map { names.contains($0) || $0 == title } == true
            isAutomatic = (named || stored.activity == activity.firstVersionImport, named || stored.activity != .custom && stored.title == nil)
        }
        if !isAutomatic.activity { activity = stored.activity }
        // The name belongs to the activity: it only changes together with it.
        if !isAutomatic.title || !isAutomatic.activity { title = stored.title }
        notes = stored.notes ?? notes
        perceivedExertion = stored.perceivedExertion ?? perceivedExertion
        exportedHealthKitID = exportedHealthKitID ?? stored.exportedHealthKitID
        fileSourceID = fileSourceID ?? stored.fileSourceID
        fillGaps(from: stored)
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
    /// True when nothing is known about the way from the previous point, for example after a pause. `nil` means no.
    public var startsSegment: Bool?

    public init(timestamp: Date, latitude: Double, longitude: Double, altitude: Double? = nil,
                horizontalAccuracy: Double, speed: Double? = nil, startsSegment: Bool? = nil) {
        self.timestamp = timestamp
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.horizontalAccuracy = horizontalAccuracy
        self.speed = speed
        self.startsSegment = startsSegment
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
