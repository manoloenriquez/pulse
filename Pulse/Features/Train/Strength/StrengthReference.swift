import Foundation
import OSLog
import PulseCore
import PulseMetrics
import PulseServices
import PulseStore

/// What the set logger needs to know about exercises: their names, and what was done last time.
@Observable
final class StrengthReference {
    private static let log = Logger(subsystem: "Pulse", category: "strength")
    @ObservationIgnored private let database: PulseDatabase
    private(set) var exercises: [String: Exercise] = [:]
    private(set) var previous: [String: [ExerciseSet]] = [:]

    init(database: PulseDatabase) { self.database = database }

    func name(_ id: String) -> String { exercises[id]?.name ?? "Removed exercise" }
    func equipment(_ id: String) -> Equipment { exercises[id]?.equipment ?? .other }

    func loadLibrary() async {
        do {
            exercises = Dictionary(try await database.exercises().map { ($0.id, $0) }, uniquingKeysWith: { _, new in new })
        } catch { Self.log.error("Library failed to load: \(error.localizedDescription, privacy: .public)") }
    }

    /// Loads the last performance of each exercise, leaving out the workout being edited.
    func loadPrevious(_ ids: some Sequence<String>, excluding workoutID: UUID?, before date: Date) async {
        for id in Set(ids) where previous[id] == nil {
            do {
                let sets = try await database.allCompletedSets(exerciseID: id).filter { ($0.completedAt ?? .distantFuture) < date }
                previous[id] = PreviousPerformance.latest(exerciseID: id, in: sets, excluding: workoutID)
            } catch { Self.log.error("History failed to load: \(error.localizedDescription, privacy: .public)") }
        }
    }

    /// The set from last time that lines up with `set`.
    func previousSet(for set: UUID, in item: StrengthLog.Item) -> ExerciseSet? {
        guard let entry = item.sets.first(where: { $0.id == set }) else { return nil }
        let position = item.sets.filter { $0.kind == entry.kind }.firstIndex { $0.id == set } ?? 0
        return PreviousPerformance.match(kind: entry.kind, position: position, in: previous[item.exerciseID] ?? [])
    }

    /// A small step up from last time, with the reason for it.
    func suggestion(for item: StrengthLog.Item, unit: WeightUnit) -> OverloadSuggestion? {
        let sets = previous[item.exerciseID] ?? []
        let increment = unit.kilograms(shown: unit.increment(for: equipment(item.exerciseID)))
        return StrengthMath.overloadSuggestion(previous: sets, repRange: Self.repRange(target: item.targetReps), incrementKilograms: increment)
    }

    /// Low-rep lifts progress over a narrow range, higher ones over a wider one.
    static func repRange(target: Int?) -> ClosedRange<Int> {
        guard let target, target > 0 else { return 8...12 }
        return target < 8 ? target...(target + 2) : (target - 2)...(target + 2)
    }
}
