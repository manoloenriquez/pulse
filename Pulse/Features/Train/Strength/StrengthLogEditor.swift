import PulseCore
import PulseMetrics
import PulseServices
import SwiftUI

/// Exercises and sets, both while training and when editing a finished workout.
struct StrengthLogEditor: View {
    let log: StrengthLog
    let reference: StrengthReference
    /// In a running workout sets are ticked off one by one. When editing, every set listed counts as done.
    var isLive = true
    let edit: ((inout StrengthLog) -> Void) -> Void
    var onComplete: (UUID) -> Void = { _ in }
    var onReopen: (UUID) -> Void = { _ in }
    let onAdd: ([String]) -> Void
    let onReplace: (UUID, String) -> Void

    private enum Sheet: Identifiable {
        case add, replace(UUID), reorder, exercise(String)
        var id: String {
            switch self {
            case .add: "add"
            case .replace(let id): "replace.\(id)"
            case .reorder: "reorder"
            case .exercise(let id): "exercise.\(id)"
            }
        }
    }

    @State private var sheet: Sheet?
    /// A set the user opened. Otherwise the next one to do is open.
    @State private var selected: UUID?
    @Environment(\.metricFormatter) private var formatter

    private var openSet: UUID? { selected ?? (isLive ? log.nextSetID : nil) }

    var body: some View {
        let numbers = Dictionary(uniqueKeysWithValues: log.items.flatMap(\.sets).enumerated().map { ($1.id, $0 + 1) })
        VStack(alignment: .leading, spacing: Space.xxl) {
            ForEach(log.blocks, id: \.first?.id) { block in
                if block.count > 1 { superset(block, numbers) } else if let item = block.first { exercise(item, numbers) }
            }
            Button { sheet = .add } label: {
                Label(log.isEmpty ? "Add exercises" : "Add exercise", systemImage: "plus").font(.body.weight(.medium))
            }
            .buttonStyle(SecondaryButtonStyle())
            .accessibilityIdentifier("strength.add")
        }
        .motionAware(value: openSet)
        .motionAware(value: log.items.map(\.id))
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .add: ExercisePicker(mode: .add) { onAdd($0) }
            case .replace(let id): ExercisePicker(mode: .replace) { if let new = $0.first { onReplace(id, new) } }
            case .reorder: ReorderExercisesSheet(log: log, name: reference.name, edit: edit)
            case .exercise(let id):
                NavigationStack {
                    ExerciseDetailView(id: id, linksToWorkouts: false).toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { self.sheet = nil } } }
                }
            }
        }
    }

    private func superset(_ block: [StrengthLog.Item], _ numbers: [UUID: Int]) -> some View {
        HStack(alignment: .top, spacing: Space.m) {
            Capsule().fill(Palette.strain).frame(width: 3).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: Space.l) {
                Text("Superset").font(.footnote.weight(.semibold)).foregroundStyle(Palette.strain)
                ForEach(block) { exercise($0, numbers) }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func exercise(_ item: StrengthLog.Item, _ numbers: [UUID: Int]) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            header(item)
            if isLive, !item.sets.contains(where: \.isCompleted) { suggestion(item) }
            ForEach(Array(item.sets.enumerated()), id: \.element.id) { index, entry in
                set(entry, at: index, in: item, number: numbers[entry.id] ?? 0)
                    .id(entry.id)
            }
            Button { edit { $0.addSet(to: item.id) } } label: {
                Label("Add set", systemImage: "plus").font(.subheadline.weight(.medium)).foregroundStyle(Palette.textSecondary)
                    .frame(minHeight: 44).contentShape(.rect)
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityLabel("Add a set of \(reference.name(item.exerciseID))")
        }
    }

    @ViewBuilder private func set(_ entry: StrengthLog.Entry, at index: Int, in item: StrengthLog.Item, number: Int) -> some View {
        let working = item.sets.prefix(index + 1).count { $0.kind == .working }
        let previous = reference.previousSet(for: entry.id, in: item)
        if entry.id == openSet {
            SetCard(title: entry.kind == .warmup ? "Warm-up" : "Set \(working) of \(item.sets.count { $0.kind == .working })", entry: entry,
                    equipment: reference.equipment(item.exerciseID), previous: previous, number: number, isLive: isLive,
                    canMoveUp: index > 0, canMoveDown: index + 1 < item.sets.count, edit: edit) { toggle(entry) }
                .padding(.vertical, Space.xs)
        } else {
            SetRow(label: entry.kind == .warmup ? "W" : "\(working)", entry: entry, previous: previous, number: number, isLive: isLive,
                   onSelect: { selected = entry.id }, onToggle: { toggle(entry) })
        }
    }

    private func toggle(_ entry: StrengthLog.Entry) {
        selected = nil
        // A number still being typed belongs to this set.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        if entry.isCompleted { onReopen(entry.id) } else { onComplete(entry.id) }
    }

    private func header(_ item: StrengthLog.Item) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Button { sheet = .exercise(item.exerciseID) } label: {
                Text(reference.name(item.exerciseID)).font(.title3.weight(.semibold)).foregroundStyle(Palette.textPrimary)
                    .multilineTextAlignment(.leading)
            }
            .buttonStyle(RowButtonStyle())
            .accessibilityHint("Shows history and cue")
            Spacer(minLength: Space.s)
            menu(item)
        }
    }

    private func menu(_ item: StrengthLog.Item) -> some View {
        Menu {
            Button("Add warm-up set", systemImage: "flame") { edit { $0.addWarmup(to: item.id) } }
            Button("Replace exercise", systemImage: "arrow.left.arrow.right") { sheet = .replace(item.id) }
            if isLive {
                Menu("Rest: \(MetricFormatter.clock(TimeInterval(item.restSeconds)))", systemImage: "timer") {
                    ForEach([0, 30, 45, 60, 75, 90, 120, 150, 180, 240, 300], id: \.self) { seconds in
                        Button(seconds == 0 ? "No timer" : MetricFormatter.clock(TimeInterval(seconds))) { edit { $0.setRest(seconds, for: item.id) } }
                    }
                }
            }
            Section {
                if item.id != log.items.last?.id { Button("Superset with next", systemImage: "link") { edit { $0.linkWithNext(item.id) } } }
                if item.supersetGroup != nil { Button("Take out of superset", systemImage: "link.badge.plus") { edit { $0.unlink(item.id) } } }
                if log.items.count > 1 { Button("Reorder exercises", systemImage: "arrow.up.arrow.down") { sheet = .reorder } }
            }
            Button("Remove exercise", systemImage: "trash", role: .destructive) { edit { $0.removeItem(item.id) } }
        } label: {
            Image(systemName: "ellipsis").font(.body.weight(.semibold)).foregroundStyle(Palette.textSecondary)
                .frame(width: 44, height: 44).contentShape(.rect)
        }
        .accessibilityLabel("Options for \(reference.name(item.exerciseID))")
    }

    /// Offered, never applied by itself.
    @ViewBuilder private func suggestion(_ item: StrengthLog.Item) -> some View {
        if let suggestion = reference.suggestion(for: item, unit: formatter.weight), suggestion.action != .repeatLoad {
            let open = item.sets.filter { $0.kind == .working }
            let isUsed = open.allSatisfy { $0.reps == suggestion.reps && $0.weightKilograms == suggestion.weightKilograms }
            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Try \(formatter.set(weight: suggestion.weightKilograms, reps: suggestion.reps))")
                        .font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                    Text(suggestion.reason).font(.footnote).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(isUsed ? "In use" : "Use") {
                    edit { log in
                        for entry in open where !entry.isCompleted {
                            log.setWeight(suggestion.weightKilograms, for: entry.id)
                            log.setReps(suggestion.reps, for: entry.id)
                        }
                    }
                }
                .font(.subheadline.weight(.semibold)).foregroundStyle(isUsed ? Palette.textSecondary : Palette.recovery)
                .frame(minWidth: 44, minHeight: 44, alignment: .trailing).disabled(isUsed)
                .accessibilityLabel("Use the suggestion")
            }
            .padding(.bottom, Space.xs)
        }
    }
}

private struct ReorderExercisesSheet: View {
    let log: StrengthLog
    let name: (String) -> String
    let edit: ((inout StrengthLog) -> Void) -> Void
    @State private var order: [StrengthLog.Item] = []
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(order) { item in
                    Text(name(item.exerciseID)).foregroundStyle(Palette.textPrimary).listRowBackground(Palette.surface)
                }
                .onMove { source, target in
                    edit { $0.moveItems(from: source, to: target) }
                    order.move(fromOffsets: source, toOffset: target)
                }
                .onDelete { offsets in
                    let ids = offsets.map { order[$0].id }
                    edit { log in ids.forEach { log.removeItem($0) } }
                    order.remove(atOffsets: offsets)
                }
            }
            .environment(\.editMode, .constant(.active))
            .scrollContentBackground(.hidden).screenBackground()
            .navigationTitle("Order").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .onAppear { order = log.items }
    }
}
