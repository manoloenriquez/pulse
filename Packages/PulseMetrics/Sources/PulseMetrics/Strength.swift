import Foundation
import PulseCore

public struct MuscleVolume: Sendable, Hashable {
    public internal(set) var sets = 0.0
    public internal(set) var volume = 0.0
}

public struct PersonalRecord: Sendable, Hashable, Identifiable {
    public enum Kind: Hashable, Sendable {
        case heaviestLoad, bestE1RM, mostReps(weightKilograms: Double?), sessionVolume
    }
    public let kind: Kind
    public let exerciseID: String
    public let workoutID: UUID
    public let setID: UUID
    public let date: Date
    public let value: Double
    public let previous: Double?
    public var id: String { "\(setID.uuidString)-\(kind)" }
}

public struct OverloadSuggestion: Sendable, Hashable {
    public enum Action: Sendable, Hashable { case repeatLoad, addReps, addWeight }
    public let action: Action
    public let weightKilograms: Double?
    public let reps: Int
    public let reason: String
}

public enum StrengthMath {
    public static func e1RM(weightKilograms kg: Double, reps: Int) -> Double? {
        guard kg.isFinite, kg > 0, (1...10).contains(reps) else { return nil }
        if reps == 1 { return kg }
        let r = Double(reps)
        return finite(kg * ((1 + r / 30) + 36 / (37 - r)) / 2)
    }

    static func working(_ set: ExerciseSet) -> Bool {
        guard set.isCompleted, set.kind == .working, (set.reps ?? 0) > 0 else { return false }
        if let kg = set.weightKilograms { return (0..<1e9).contains(kg) }
        return true
    }

    private static func ordered(_ sets: [ExerciseSet]) -> [ExerciseSet] {
        sets.filter(working).sorted {
            ($0.completedAt ?? .distantPast, $0.exerciseOrder, $0.setOrder, $0.id.uuidString) <
            ($1.completedAt ?? .distantPast, $1.exerciseOrder, $1.setOrder, $1.id.uuidString)
        }
    }

    private static func load(_ set: ExerciseSet) -> Double {
        Double(set.reps ?? 0) * (set.weightKilograms ?? 0)
    }

    public static func volume(sets: [ExerciseSet]) -> Double {
        sets.lazy.filter(working).reduce(0) { $0 + load($1) }
    }

    /// A set belongs to the week it was in where it was done, also after travelling on.
    public static func weeklyVolume(sets: [ExerciseSet], exercises: [Exercise], weekOf day: LocalDay,
                                    timeline: TimeZoneTimeline) -> [MuscleGroup: MuscleVolume] {
        let catalog = Dictionary(exercises.map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        var totals = [MuscleGroup: MuscleVolume]()
        for set in sets where working(set) {
            guard let date = set.completedAt, timeline.day(for: date).startOfWeek == day.startOfWeek,
                  let exercise = catalog[set.exerciseID] else { continue }
            let primary = Set(exercise.primaryMuscles)
            for muscle in primary.union(exercise.secondaryMuscles) {
                let share = primary.contains(muscle) ? 1.0 : 0.5
                totals[muscle, default: MuscleVolume()].sets += share
                totals[muscle, default: MuscleVolume()].volume += load(set) * share
            }
        }
        return totals
    }

    private struct Session: Hashable {
        let workout: UUID
        let exercise: String
        init(_ set: ExerciseSet) { workout = set.workoutID; exercise = set.exerciseID }
    }

    /// Includes the initial benchmark (previous == nil). A tie is never a new record.
    public static func personalRecords(sets: [ExerciseSet]) -> [PersonalRecord] {
        let sorted = ordered(sets)
        let last = Dictionary(sorted.map { (Session($0), $0.id) }, uniquingKeysWith: { _, new in new })
        var best = [String: [PersonalRecord.Kind: Double]]()
        var totals = [Session: Double](), records = [PersonalRecord]()
        for set in sorted {
            guard let date = set.completedAt, let reps = set.reps else { continue }
            let key = Session(set)
            func consider(_ kind: PersonalRecord.Kind, _ value: Double) {
                let previous = best[set.exerciseID]?[kind]
                guard value > (previous ?? 0) else { return }
                best[set.exerciseID, default: [:]][kind] = value
                records.append(PersonalRecord(kind: kind, exerciseID: set.exerciseID, workoutID: set.workoutID,
                                              setID: set.id, date: date, value: value, previous: previous))
            }
            if let kg = set.weightKilograms {
                consider(.heaviestLoad, kg)
                if let max = e1RM(weightKilograms: kg, reps: reps) { consider(.bestE1RM, max) }
            }
            consider(.mostReps(weightKilograms: set.weightKilograms), Double(reps))
            totals[key, default: 0] += load(set)
            if last[key] == set.id, let total = totals[key] { consider(.sessionVolume, total) }
        }
        return records
    }

    public static func previousPerformance(exerciseID: String, sets: [ExerciseSet], before: Date,
                                           excluding workoutID: UUID? = nil) -> [ExerciseSet] {
        let candidates = ordered(sets.filter {
            $0.exerciseID == exerciseID && $0.workoutID != workoutID && ($0.completedAt ?? .distantFuture) < before
        })
        guard let last = candidates.last else { return [] }
        return candidates.filter { $0.workoutID == last.workoutID }
    }

    public static func overloadSuggestion(previous: [ExerciseSet], repRange: ClosedRange<Int> = 8...12,
                                           incrementKilograms: Double = 2.5) -> OverloadSuggestion? {
        let sets = ordered(previous)
        guard let last = sets.last, repRange.lowerBound > 0, repRange.upperBound < Int.max,
              incrementKilograms.isFinite, incrementKilograms > 0 else { return nil }
        let matching = sets.filter {
            $0.exerciseID == last.exerciseID && $0.workoutID == last.workoutID && $0.weightKilograms == last.weightKilograms
        }
        guard let lowest = matching.compactMap(\.reps).min() else { return nil }
        if matching.contains(where: { ($0.rpe ?? 0) >= 9 || ($0.repsInReserve ?? 2) <= 1 }) {
            return .init(action: .repeatLoad, weightKilograms: last.weightKilograms, reps: lowest,
                         reason: "You reported high effort or at most one rep left. Repeat this load and rep count.")
        }
        if lowest >= repRange.upperBound {
            if let kg = last.weightKilograms, kg > 0, let next = finite(kg + incrementKilograms) {
                return .init(action: .addWeight, weightKilograms: next, reps: repRange.lowerBound,
                             reason: "You reached the top of your range on every set at this load. Add weight and restart at the lower end.")
            }
            return .init(action: .repeatLoad, weightKilograms: last.weightKilograms, reps: lowest,
                         reason: "You reached your rep target without added load. Repeat it with steady form.")
        }
        return .init(action: .addReps, weightKilograms: last.weightKilograms, reps: lowest + 1,
                     reason: "You still have room in your rep range. Add one rep to your shortest set before increasing weight.")
    }
}
