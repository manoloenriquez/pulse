import Foundation

public enum PhysiologicalSex: String, Sendable, Codable, CaseIterable, Hashable { case female, male, unspecified }
public enum UnitSystem: String, Sendable, Codable, CaseIterable, Hashable { case metric, imperial }
public enum WeightUnit: String, Sendable, Codable, CaseIterable, Hashable { case kilograms, pounds }
public enum FitnessGoal: String, Sendable, Codable, CaseIterable, Hashable, Identifiable {
    case generalHealth, buildFitness, buildStrength, sleepBetter, manageStress, returnToTraining
    public var id: String { rawValue }
}

public struct UserProfile: Hashable, Sendable, Codable {
    public var name: String
    public var birthDate: Date?
    public var sex: PhysiologicalSex
    public var heightMeters: Double?
    public var bodyMassKilograms: Double?
    /// Measured or chosen by the user. When `nil`, an age-based estimate is used and labelled as such.
    public var manualMaximumHeartRate: Double?
    public var manualRestingHeartRate: Double?
    public var units: UnitSystem
    public var weightUnit: WeightUnit
    public var goals: Set<FitnessGoal>
    public var weeklyTrainingDays: Int
    /// The user's own sleep requirement before debt and strain adjustments.
    public var sleepGoalMinutes: Double
    /// Minutes after local midnight.
    public var typicalBedtimeMinutes: Int
    public var typicalWakeMinutes: Int

    public init(name: String = "", birthDate: Date? = nil, sex: PhysiologicalSex = .unspecified,
                heightMeters: Double? = nil, bodyMassKilograms: Double? = nil, manualMaximumHeartRate: Double? = nil,
                manualRestingHeartRate: Double? = nil, units: UnitSystem = .metric, weightUnit: WeightUnit = .kilograms,
                goals: Set<FitnessGoal> = [], weeklyTrainingDays: Int = 4, sleepGoalMinutes: Double = 480,
                typicalBedtimeMinutes: Int = 23 * 60, typicalWakeMinutes: Int = 7 * 60) {
        self.name = name
        self.birthDate = birthDate
        self.sex = sex
        self.heightMeters = heightMeters
        self.bodyMassKilograms = bodyMassKilograms
        self.manualMaximumHeartRate = manualMaximumHeartRate
        self.manualRestingHeartRate = manualRestingHeartRate
        self.units = units
        self.weightUnit = weightUnit
        self.goals = goals
        self.weeklyTrainingDays = weeklyTrainingDays
        self.sleepGoalMinutes = sleepGoalMinutes
        self.typicalBedtimeMinutes = typicalBedtimeMinutes
        self.typicalWakeMinutes = typicalWakeMinutes
    }

    public func age(on date: Date) -> Double? {
        birthDate.map { date.timeIntervalSince($0) / (365.2425 * 86_400) }
    }
}
