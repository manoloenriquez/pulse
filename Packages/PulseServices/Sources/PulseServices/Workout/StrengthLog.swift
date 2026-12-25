import Foundation
import PulseCore

/// The exercises and sets of one strength session, in the order they are done.
public struct StrengthLog: Sendable, Hashable, Codable {
    public struct Entry: Sendable, Hashable, Codable, Identifiable {
        public let id: UUID
        public var weightKilograms: Double?
        public var reps: Int?
        public var kind: SetKind
        public var rpe: Double?
        public var repsInReserve: Int?
        public var completedAt: Date?
        public var isCompleted: Bool { completedAt != nil }

        public init(id: UUID = UUID(), kind: SetKind = .working, weightKilograms: Double? = nil, reps: Int? = nil, rpe: Double? = nil,
                    repsInReserve: Int? = nil, completedAt: Date? = nil) {
            self.id = id
            self.kind = kind
            self.weightKilograms = weightKilograms
            self.reps = reps
            self.rpe = rpe
            self.repsInReserve = repsInReserve
            self.completedAt = completedAt
        }

        /// The same load and reps, not done yet.
        func repeated() -> Entry { Entry(kind: kind, weightKilograms: weightKilograms, reps: reps) }
    }

    public struct Item: Sendable, Hashable, Codable, Identifiable {
        public let id: UUID
        public var exerciseID: String
        public fileprivate(set) var supersetGroup: Int?
        public var restSeconds: Int
        public var targetReps: Int?
        public var sets: [Entry]

        public init(id: UUID = UUID(), exerciseID: String, supersetGroup: Int? = nil, restSeconds: Int = 120, targetReps: Int? = nil, sets: [Entry]) {
            self.id = id
            self.exerciseID = exerciseID
            self.supersetGroup = supersetGroup
            self.restSeconds = restSeconds
            self.targetReps = targetReps
            self.sets = sets
        }

        public var isFinished: Bool { !sets.isEmpty && sets.allSatisfy(\.isCompleted) }
    }

    public private(set) var items: [Item]

    public init(items: [Item] = []) {
        self.items = items
        normalizeGroups()
    }

    public var isEmpty: Bool { items.isEmpty }
    public var completedSetCount: Int { items.reduce(0) { $0 + $1.sets.count(where: \.isCompleted) } }
    public var setCount: Int { items.reduce(0) { $0 + $1.sets.count } }
    /// Completed working sets only, matching `StrengthMath.volume`.
    public var volumeKilograms: Double {
        items.reduce(0) { total, item in
            total + item.sets.reduce(0) { $1.isCompleted && $1.kind == .working ? $0 + Double($1.reps ?? 0) * ($1.weightKilograms ?? 0) : $0 }
        }
    }

    public func item(_ id: UUID) -> Item? { items.first { $0.id == id } }
    public func item(containing set: UUID) -> Item? { items.first { $0.sets.contains { $0.id == set } } }
    public func set(_ id: UUID) -> Entry? { position(of: id).map { items[$0.item].sets[$0.set] } }

    private func position(of set: UUID) -> (item: Int, set: Int)? {
        for (index, item) in items.enumerated() {
            if let position = item.sets.firstIndex(where: { $0.id == set }) { return (index, position) }
        }
        return nil
    }

    // MARK: Order of work

    /// Exercises that belong together: a superset, or a single exercise.
    public var blocks: [[Item]] {
        var result: [[Item]] = []
        for item in items {
            if let group = item.supersetGroup, result.last?.first?.supersetGroup == group {
                result[result.count - 1].append(item)
            } else { result.append([item]) }
        }
        return result
    }

    /// Set identifiers in the order they are performed. Within a superset the exercises take turns:
    /// first every warm-up, then round by round.
    public var performanceOrder: [UUID] { blocks.flatMap(Self.order) }

    private static func order(_ block: [Item]) -> [UUID] {
        guard block.count > 1 else { return block.first?.sets.map(\.id) ?? [] }
        let warmups = block.flatMap { $0.sets.filter { $0.kind == .warmup }.map(\.id) }
        let working = block.map { $0.sets.filter { $0.kind == .working }.map(\.id) }
        let rounds = working.map(\.count).max() ?? 0
        return warmups + (0..<rounds).flatMap { round in working.compactMap { round < $0.count ? $0[round] : nil } }
    }

    /// The set to do now. Stays with the block that was worked on last, and returns to skipped sets at the end.
    public var nextSetID: UUID? {
        let order = performanceOrder
        let open = Set(items.flatMap(\.sets).filter { !$0.isCompleted }.map(\.id))
        let lastDone = items.flatMap(\.sets).filter(\.isCompleted).max { ($0.completedAt ?? .distantPast) < ($1.completedAt ?? .distantPast) }
        if let lastDone, let index = order.firstIndex(of: lastDone.id) {
            if let next = order[(index + 1)...].first(where: open.contains) { return next }
        }
        return order.first(where: open.contains)
    }

    /// Rest to take after `set`, or `nil` when the next exercise of the superset follows at once or nothing is left.
    func restSeconds(after set: UUID) -> Int? {
        guard let block = blocks.first(where: { $0.contains { $0.sets.contains { $0.id == set } } }),
              let item = block.first(where: { $0.sets.contains { $0.id == set } }), items.contains(where: { !$0.isFinished && !$0.sets.isEmpty }) else { return nil }
        guard block.count > 1, let entry = item.sets.first(where: { $0.id == set }), entry.kind == .working else { return item.restSeconds }
        let round = item.sets.filter { $0.kind == .working }.firstIndex { $0.id == set } ?? 0
        let later = block.drop { $0.id != item.id }.dropFirst()
        let hasPartner = later.contains { partner in
            let sets = partner.sets.filter { $0.kind == .working }
            return round < sets.count && !sets[round].isCompleted
        }
        return hasPartner ? nil : block.map(\.restSeconds).max()
    }

    // MARK: Sets

    /// Marks a set done and reports how long to rest.
    @discardableResult
    public mutating func complete(_ set: UUID, at date: Date) -> Int? {
        guard let at = position(of: set) else { return nil }
        items[at.item].sets[at.set].completedAt = date
        return restSeconds(after: set)
    }

    public mutating func reopen(_ set: UUID) {
        guard let at = position(of: set) else { return }
        items[at.item].sets[at.set].completedAt = nil
    }

    /// Changes one set. Later open sets that still had the same value follow, so a new weight is entered once.
    public mutating func setWeight(_ kilograms: Double?, for set: UUID) { change(set, \.weightKilograms, to: kilograms.map { max(0, $0) }) }
    public mutating func setReps(_ reps: Int?, for set: UUID) { change(set, \.reps, to: reps.map { min(max(0, $0), 999) }) }

    private mutating func change<Value: Equatable>(_ set: UUID, _ field: WritableKeyPath<Entry, Value>, to value: Value) {
        guard let at = position(of: set) else { return }
        let old = items[at.item].sets[at.set]
        items[at.item].sets[at.set][keyPath: field] = value
        guard !old.isCompleted else { return }
        for index in items[at.item].sets.indices.dropFirst(at.set + 1) {
            let later = items[at.item].sets[index]
            if !later.isCompleted, later.kind == old.kind, later[keyPath: field] == old[keyPath: field] {
                items[at.item].sets[index][keyPath: field] = value
            }
        }
    }

    public mutating func setKind(_ kind: SetKind, for set: UUID) { update(set) { $0.kind = kind } }
    /// Effort is given either as RPE or as reps in reserve, never both.
    public mutating func setRPE(_ rpe: Double?, for set: UUID) { update(set) { $0.rpe = rpe; $0.repsInReserve = nil } }
    public mutating func setRepsInReserve(_ reps: Int?, for set: UUID) { update(set) { $0.repsInReserve = reps; $0.rpe = nil } }

    private mutating func update(_ set: UUID, _ change: (inout Entry) -> Void) {
        guard let at = position(of: set) else { return }
        change(&items[at.item].sets[at.set])
    }

    /// Adds a copy of the last set, ready to be done.
    public mutating func addSet(to item: UUID) {
        guard let index = items.firstIndex(where: { $0.id == item }) else { return }
        items[index].sets.append(items[index].sets.last?.repeated() ?? Entry(reps: PreviousPerformance.startingReps))
    }

    /// Adds a warm-up in front of the working sets, at half the working load.
    public mutating func addWarmup(to item: UUID) {
        guard let index = items.firstIndex(where: { $0.id == item }) else { return }
        let first = items[index].sets.firstIndex { $0.kind == .working } ?? items[index].sets.count
        let load = items[index].sets.first { $0.kind == .working }?.weightKilograms
        items[index].sets.insert(Entry(kind: .warmup, weightKilograms: load.map { ($0 / 2 / 2.5).rounded() * 2.5 }, reps: 8), at: first)
    }

    public mutating func removeSet(_ set: UUID) {
        guard let at = position(of: set) else { return }
        items[at.item].sets.remove(at: at.set)
    }

    /// Moves a set by `offset` places within its exercise.
    public mutating func moveSet(_ set: UUID, by offset: Int) {
        guard let at = position(of: set), items[at.item].sets.indices.contains(at.set + offset) else { return }
        let entry = items[at.item].sets.remove(at: at.set)
        items[at.item].sets.insert(entry, at: at.set + offset)
    }

    // MARK: Exercises

    public mutating func add(_ item: Item) {
        var item = item
        item.supersetGroup = nil
        items.append(item)
    }

    public mutating func removeItem(_ id: UUID) {
        items.removeAll { $0.id == id }
        normalizeGroups()
    }

    /// Swaps the exercise. Completed sets stay on record under the exercise they were done with.
    public mutating func replaceItem(_ id: UUID, with new: Item) {
        guard let index = items.firstIndex(where: { $0.id == id }) else { return }
        var new = new
        new.supersetGroup = items[index].supersetGroup
        items[index].sets.removeAll { !$0.isCompleted }
        if items[index].sets.isEmpty { items[index] = new } else { items.insert(new, at: index + 1) }
        normalizeGroups()
    }

    /// Same meaning as `onMove`: `offset` refers to positions before the move.
    public mutating func moveItems(from source: IndexSet, to offset: Int) {
        let moving = source.filter(items.indices.contains).map { items[$0] }
        let target = offset - source.count { $0 < offset }
        for index in source.reversed() where items.indices.contains(index) { items.remove(at: index) }
        items.insert(contentsOf: moving, at: min(max(0, target), items.count))
        normalizeGroups()
    }

    public mutating func setRest(_ seconds: Int, for item: UUID) {
        guard let index = items.firstIndex(where: { $0.id == item }) else { return }
        items[index].restSeconds = min(max(0, seconds), 900)
    }

    /// Joins an exercise with the one after it, including a superset either already belongs to.
    public mutating func linkWithNext(_ item: UUID) {
        guard let index = items.firstIndex(where: { $0.id == item }), index + 1 < items.count else { return }
        let group = items[index].supersetGroup ?? items[index + 1].supersetGroup ?? ((items.compactMap(\.supersetGroup).max() ?? 0) + 1)
        let absorbed = items[index + 1].supersetGroup
        items[index].supersetGroup = group
        items[index + 1].supersetGroup = group
        if let absorbed { for other in items.indices where items[other].supersetGroup == absorbed { items[other].supersetGroup = group } }
        normalizeGroups()
    }

    public mutating func unlink(_ item: UUID) {
        guard let index = items.firstIndex(where: { $0.id == item }) else { return }
        items[index].supersetGroup = nil
        normalizeGroups()
    }

    /// A superset is at least two neighbours. Groups that were torn apart are renumbered or dissolved.
    private mutating func normalizeGroups() {
        var number = 0, index = 0
        while index < items.count {
            guard let group = items[index].supersetGroup else { index += 1; continue }
            let end = items[index...].firstIndex { $0.supersetGroup != group } ?? items.count
            if end - index > 1 { number += 1 }
            let replacement = end - index > 1 ? number : nil
            for member in index..<end { items[member].supersetGroup = replacement }
            index = end
        }
    }

    // MARK: Conversion

    /// Rows to store. Sets that were not done are left out.
    public func exerciseSets(workoutID: UUID) -> [ExerciseSet] {
        let done = items.filter { $0.sets.contains(where: \.isCompleted) }
        return done.enumerated().flatMap { order, item in
            item.sets.filter(\.isCompleted).enumerated().map { position, entry in
                ExerciseSet(id: entry.id, workoutID: workoutID, exerciseID: item.exerciseID, exerciseOrder: order, setOrder: position,
                            supersetGroup: item.supersetGroup, kind: entry.kind, reps: entry.reps, weightKilograms: entry.weightKilograms,
                            rpe: entry.rpe, repsInReserve: entry.repsInReserve, completedAt: entry.completedAt)
            }
        }
    }

    /// An editable copy of stored sets.
    public init(sets: [ExerciseSet]) {
        let grouped = Dictionary(grouping: sets, by: \.exerciseOrder)
        self.init(items: grouped.keys.sorted().compactMap { order in
            guard let rows = grouped[order]?.sorted(by: { $0.setOrder < $1.setOrder }), let first = rows.first else { return nil }
            return Item(exerciseID: first.exerciseID, supersetGroup: first.supersetGroup, sets: rows.map {
                Entry(id: $0.id, kind: $0.kind, weightKilograms: $0.weightKilograms, reps: $0.reps, rpe: $0.rpe, repsInReserve: $0.repsInReserve, completedAt: $0.completedAt)
            })
        })
    }

    /// The same plan again, with nothing done yet.
    public func repeated() -> StrengthLog {
        StrengthLog(items: items.map {
            Item(exerciseID: $0.exerciseID, supersetGroup: $0.supersetGroup, restSeconds: $0.restSeconds, targetReps: $0.targetReps, sets: $0.sets.map { $0.repeated() })
        })
    }

    /// A template as a plan. What was lifted last time wins over the template's own numbers.
    public init(template: WorkoutTemplate, previous: [String: [ExerciseSet]]) {
        self.init(items: template.entries.map { entry in
            let last = previous[entry.exerciseID] ?? []
            let planned = Array(repeating: SetKind.warmup, count: entry.warmupSets) + Array(repeating: .working, count: max(entry.workingSets, 0))
            var seen: [SetKind: Int] = [:]
            let sets = planned.map { kind in
                let position = seen[kind, default: 0]
                seen[kind] = position + 1
                let match = PreviousPerformance.match(kind: kind, position: position, in: last)
                let load = match?.weightKilograms ?? (kind == .working ? entry.targetWeightKilograms : entry.targetWeightKilograms.map { ($0 / 2 / 2.5).rounded() * 2.5 })
                return Entry(kind: kind, weightKilograms: load, reps: match?.reps ?? entry.targetReps)
            }
            return Item(exerciseID: entry.exerciseID, supersetGroup: entry.supersetGroup, restSeconds: entry.restSeconds, targetReps: entry.targetReps, sets: sets)
        })
    }

    public func template(id: UUID = UUID(), name: String, updatedAt: Date) -> WorkoutTemplate {
        WorkoutTemplate(id: id, name: name, entries: items.map { item in
            let working = item.sets.filter { $0.kind == .working }
            return .init(exerciseID: item.exerciseID, supersetGroup: item.supersetGroup, warmupSets: item.sets.count - working.count,
                         workingSets: working.count, targetReps: item.targetReps ?? working.compactMap(\.reps).min(),
                         targetWeightKilograms: working.last?.weightKilograms, restSeconds: item.restSeconds)
        }, updatedAt: updatedAt)
    }
}

/// What was done the last time an exercise appeared, warm-ups included.
public enum PreviousPerformance {
    /// `sets` may span any number of workouts and exercises.
    public static func latest(exerciseID: String, in sets: [ExerciseSet], excluding workoutID: UUID? = nil) -> [ExerciseSet] {
        let candidates = sets.filter { $0.exerciseID == exerciseID && $0.isCompleted && $0.workoutID != workoutID }
        guard let last = candidates.max(by: { ($0.completedAt ?? .distantPast) < ($1.completedAt ?? .distantPast) }) else { return [] }
        return candidates.filter { $0.workoutID == last.workoutID }.sorted { ($0.exerciseOrder, $0.setOrder) < ($1.exerciseOrder, $1.setOrder) }
    }

    /// The set that lines up with position `position` among sets of the same kind; extra sets use the last one.
    public static func match(kind: SetKind, position: Int, in previous: [ExerciseSet]) -> ExerciseSet? {
        let same = previous.filter { $0.kind == kind }
        return same.indices.contains(position) ? same[position] : same.last
    }

    /// Offered when nothing is known about an exercise yet.
    public static let startingReps = 8

    /// Sets for an exercise added during a workout: last time's sets again, or three without a load.
    public static func plan(from previous: [ExerciseSet]) -> [StrengthLog.Entry] {
        previous.isEmpty ? (0..<3).map { _ in .init(reps: startingReps) } : previous.map { .init(kind: $0.kind, weightKilograms: $0.weightKilograms, reps: $0.reps) }
    }
}
