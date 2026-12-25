import PulseCore
import PulseServices
import SwiftUI

/// What a template holds, with one button to begin.
struct TemplatePreview: View {
    let template: WorkoutTemplate
    /// Called with the action to run once this sheet is gone.
    let onStart: (WorkoutTemplate) -> Void
    @State private var current: WorkoutTemplate?
    @State private var names: [String: Exercise] = [:]
    @State private var isEditing = false
    @State private var asksToDelete = false
    @State private var failed = false
    @Environment(\.services) private var services
    @Environment(\.metricFormatter) private var formatter
    @Environment(\.dismiss) private var dismiss

    private var shown: WorkoutTemplate { current ?? template }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(shown.entries) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(names[entry.exerciseID]?.name ?? "Exercise").font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary)
                                if entry.supersetGroup != nil { Text("Superset").font(.footnote).foregroundStyle(Palette.strain) }
                            }
                            Spacer(minLength: Space.s)
                            Text(plan(entry)).font(.subheadline.monospacedDigit()).foregroundStyle(Palette.textSecondary)
                        }
                        .padding(.vertical, Space.m)
                        .accessibilityElement(children: .combine)
                        RowDivider()
                    }
                    Text("Sets start with what you lifted last time.").font(.footnote).foregroundStyle(Palette.textSecondary).padding(.top, Space.m)
                    if failed { Text("That did not work. Your template is unchanged.").font(.footnote).foregroundStyle(Palette.caution).padding(.top, Space.s) }
                }
                .padding(.horizontal, Space.l)
            }
            .screenBackground()
            .navigationTitle(shown.name).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
                ToolbarItem(placement: .primaryAction) {
                    Menu("Options", systemImage: "ellipsis") {
                        Button("Edit template", systemImage: "pencil") { isEditing = true }
                        Button("Delete template", systemImage: "trash", role: .destructive) { asksToDelete = true }
                    }
                }
            }
            .safeAreaInset(edge: .bottom) {
                PrimaryActionButton("Start \(shown.name)") { onStart(shown) }
                    .disabled(shown.entries.isEmpty).padding(Space.l).background(.bar)
                    .accessibilityIdentifier("template.start")
            }
            .confirmationDialog("Delete \(shown.name)?", isPresented: $asksToDelete, titleVisibility: .visible) {
                Button("Delete template", role: .destructive, action: delete)
            } message: { Text("Workouts you did with it stay in your history.") }
        }
        .presentationDetents([.medium, .large])
        .task { names = Dictionary((try? await services?.database.exercises())?.map { ($0.id, $0) } ?? [], uniquingKeysWith: { first, _ in first }) }
        .sheet(isPresented: $isEditing) { TemplateEditor(template: shown) { current = $0 } }
    }

    private func plan(_ entry: WorkoutTemplate.Entry) -> String {
        let sets = entry.warmupSets > 0 ? "\(entry.warmupSets) + \(entry.workingSets)" : "\(entry.workingSets)"
        return entry.targetReps.map { "\(sets) × \($0)" } ?? "\(sets) sets"
    }

    private func delete() {
        Task {
            do {
                try await services?.database.deleteTemplate(id: template.id)
                dismiss()
            } catch { failed = true }
        }
    }
}

/// Creates or changes a template.
struct TemplateEditor: View {
    let template: WorkoutTemplate?
    var onSave: (WorkoutTemplate) -> Void = { _ in }

    @State private var name = ""
    @State private var entries: [WorkoutTemplate.Entry] = []
    @State private var exercises: [String: Exercise] = [:]
    @State private var addsExercises = false
    @State private var expanded: UUID?
    @State private var failed = false
    @Environment(\.services) private var services
    @Environment(\.metricFormatter) private var formatter
    @Environment(\.dismiss) private var dismiss

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                Section { TextField("Name, for example Push", text: $name) }.listRowBackground(Palette.surface)
                Section {
                    ForEach($entries) { $entry in row($entry) }
                        .onMove { entries.move(fromOffsets: $0, toOffset: $1); tidyGroups() }
                        .onDelete { entries.remove(atOffsets: $0); tidyGroups() }
                    Button("Add exercises", systemImage: "plus") { addsExercises = true }
                } header: { Text("Exercises") } footer: {
                    Text("Hold and drag to reorder. Loads come from your last session; the target is only used the first time.")
                }
                .listRowBackground(Palette.surface)
                if failed { Text("The template could not be saved. Try again.").foregroundStyle(Palette.caution).listRowBackground(Palette.surface) }
            }
            .scrollContentBackground(.hidden).screenBackground()
            .navigationTitle(template == nil ? "New template" : "Edit template").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(trimmed.isEmpty || entries.isEmpty) }
                KeyboardDoneToolbar()
            }
        }
        .task {
            name = template?.name ?? ""
            entries = template?.entries ?? []
            await loadExercises()
        }
        .sheet(isPresented: $addsExercises) {
            ExercisePicker(mode: .add) { ids in
                entries += ids.map { .init(exerciseID: $0, targetReps: PreviousPerformance.startingReps) }
                Task { await loadExercises() }
            }
        }
    }

    private func row(_ entry: Binding<WorkoutTemplate.Entry>) -> some View {
        let value = entry.wrappedValue
        return DisclosureGroup(isExpanded: Binding { expanded == value.id } set: { expanded = $0 ? value.id : nil }) {
            Stepper("Warm-up sets: \(value.warmupSets)", value: entry.warmupSets, in: 0...10)
            Stepper("Working sets: \(value.workingSets)", value: entry.workingSets, in: 1...20)
            Stepper("Reps: \(value.targetReps ?? 8)", value: Binding { value.targetReps ?? 8 } set: { entry.wrappedValue.targetReps = $0 }, in: 1...100)
            HStack {
                Text("Starting load")
                Spacer()
                NumberField(title: "Starting load", value: value.targetWeightKilograms.map(formatter.weight.shown(kilograms:)), font: .body.monospacedDigit(), alignment: .trailing) {
                    entry.wrappedValue.targetWeightKilograms = $0 > 0 ? formatter.weight.kilograms(shown: $0) : nil
                }
                .frame(width: 80)
                Text(formatter.weight == .kilograms ? "kg" : "lb").foregroundStyle(Palette.textSecondary)
            }
            Stepper("Rest: \(MetricFormatter.clock(TimeInterval(value.restSeconds)))", value: entry.restSeconds, in: 0...600, step: 15)
            if let index = entries.firstIndex(where: { $0.id == value.id }), index + 1 < entries.count {
                Toggle("Superset with next", isOn: Binding { value.supersetGroup != nil && entries[index + 1].supersetGroup == value.supersetGroup } set: { link(index, $0) })
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(exercises[value.exerciseID]?.name ?? "Exercise").font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary)
                Text("\(value.workingSets) × \(value.targetReps ?? 8)" + (value.supersetGroup == nil ? "" : " · Superset")).font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
        }
    }

    private func link(_ index: Int, _ isOn: Bool) {
        var log = StrengthLog(items: entries.map { .init(id: $0.id, exerciseID: $0.exerciseID, supersetGroup: $0.supersetGroup, sets: []) })
        if isOn { log.linkWithNext(entries[index].id) } else { log.unlink(entries[index].id) }
        for (position, item) in log.items.enumerated() { entries[position].supersetGroup = item.supersetGroup }
    }

    /// The log knows how groups behave when neighbours change.
    private func tidyGroups() {
        let log = StrengthLog(items: entries.map { .init(id: $0.id, exerciseID: $0.exerciseID, supersetGroup: $0.supersetGroup, sets: []) })
        for (position, item) in log.items.enumerated() { entries[position].supersetGroup = item.supersetGroup }
    }

    private func loadExercises() async {
        let all = (try? await services?.database.exercises()) ?? []
        exercises = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    private func save() {
        guard let services else { return }
        let result = WorkoutTemplate(id: template?.id ?? UUID(), name: trimmed, entries: entries, updatedAt: services.now())
        Task {
            do {
                try await services.database.save(template: result)
                onSave(result)
                dismiss()
            } catch { failed = true }
        }
    }
}
