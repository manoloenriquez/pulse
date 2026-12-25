import PulseCore
import PulseServices
import SwiftUI

/// The exercise library: to add, to replace, or to look around.
struct ExercisePicker: View {
    enum Mode { case add, replace, browse }

    let mode: Mode
    var onPick: ([String]) -> Void = { _ in }

    @State private var exercises: [Exercise] = []
    @State private var recent: [String] = []
    @State private var isLoaded = false
    @State private var failed = false
    @State private var query = ""
    @State private var muscle: MuscleGroup?
    @State private var equipment: Equipment?
    @State private var showsArchived = false
    /// In the order they were tapped, which is the order they are added in.
    @State private var picked: [String] = []
    @State private var editing: Exercise?
    @State private var createsNew = false
    @Environment(\.services) private var services
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            list
                .navigationTitle(mode == .browse ? "Exercises" : (mode == .add ? "Add exercises" : "Replace exercise"))
                .navigationBarTitleDisplayMode(.inline)
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name, muscle or equipment")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(mode == .browse ? "Done" : "Cancel") { dismiss() } }
                    ToolbarItem(placement: .primaryAction) { Button("New exercise", systemImage: "plus") { createsNew = true } }
                }
                .safeAreaInset(edge: .bottom) {
                    if mode == .add, !picked.isEmpty {
                        PrimaryActionButton(picked.count == 1 ? "Add 1 exercise" : "Add \(picked.count) exercises") {
                            onPick(picked)
                            dismiss()
                        }
                        .accessibilityIdentifier("exercises.add").bottomBar()
                    }
                }
                .navigationDestination(for: String.self) { ExerciseDetailView(id: $0, linksToWorkouts: false) }
        }
        .task { await load() }
        .sheet(isPresented: $createsNew, onDismiss: reload) {
            ExerciseEditor(exercise: nil, suggestedName: query) { if mode == .add { picked.append($0.id) } }
        }
        .sheet(item: $editing, onDismiss: reload) { ExerciseEditor(exercise: $0) }
    }

    private var list: some View {
        List {
            Section {
                HStack(spacing: Space.xl) {
                    filter("Muscle", selection: $muscle, all: MuscleGroup.allCases, title: \.title)
                    filter("Equipment", selection: $equipment, all: Equipment.allCases, title: \.title)
                    Spacer()
                }
                .listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
            if failed {
                ErrorState(title: "Exercises could not be loaded", message: "Your data is unchanged.", retry: reload).listRowBackground(Color.clear)
            } else if isLoaded, results.isEmpty {
                EmptyState(symbol: "magnifyingglass", title: "Nothing matches", message: "Change the search or the filters, or create your own exercise.",
                           actionTitle: "New exercise") { createsNew = true }
                    .listRowBackground(Color.clear)
            } else {
                if !isFiltering, !recentExercises.isEmpty { section("Recent", recentExercises) }
                section(isFiltering ? "\(results.count) found" : "All exercises", results)
            }
            if mode == .browse, exercises.contains(where: \.isArchived) {
                Toggle("Show archived", isOn: $showsArchived).listRowBackground(Palette.surface)
            }
        }
        .listStyle(.plain).listSectionSpacing(0).contentMargins(.top, 0, for: .scrollContent)
        .scrollContentBackground(.hidden).screenBackground()
        .scrollDismissesKeyboard(.immediately)
    }

    private func section(_ title: String, _ items: [Exercise]) -> some View {
        Section {
            ForEach(items) { exercise in row(exercise).listRowBackground(Color.clear).listRowSeparatorTint(Palette.hairline) }
        } header: { Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.textSecondary) }
    }

    @ViewBuilder private func row(_ exercise: Exercise) -> some View {
        Group {
            if mode == .browse {
                NavigationLink(value: exercise.id) { label(exercise) }
            } else {
                Button { pick(exercise) } label: {
                    HStack {
                        label(exercise)
                        Spacer()
                        if let position = picked.firstIndex(of: exercise.id) {
                            Image(systemName: "\(min(position + 1, 50)).circle.fill").font(.title2).foregroundStyle(Palette.recovery)
                        }
                    }
                    .contentShape(.rect)
                }
                .accessibilityAddTraits(picked.contains(exercise.id) ? .isSelected : [])
            }
        }
        .swipeActions(edge: .trailing) {
            Button("Edit") { editing = exercise }.tint(Palette.strain)
            if exercise.isCustom || exercise.isArchived {
                Button(exercise.isArchived ? "Restore" : "Archive") { archive(exercise) }.tint(Palette.caution)
            }
        }
    }

    private func label(_ exercise: Exercise) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(exercise.name).font(.body.weight(.medium)).foregroundStyle(exercise.isArchived ? Palette.textSecondary : Palette.textPrimary)
            Text(exercise.summary).font(.subheadline).foregroundStyle(Palette.textSecondary)
        }
        .padding(.vertical, Space.xs)
        .accessibilityElement(children: .combine)
    }

    private func filter<Value: Hashable & Identifiable>(_ name: String, selection: Binding<Value?>, all: [Value], title: KeyPath<Value, String>) -> some View {
        Menu {
            Picker(name, selection: selection) {
                Text("Any").tag(Value?.none)
                ForEach(all) { Text($0[keyPath: title]).tag(Value?.some($0)) }
            }
        } label: {
            HStack(spacing: Space.xs) {
                Text(selection.wrappedValue.map { $0[keyPath: title] } ?? name)
                Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold))
            }
            .font(.subheadline.weight(.medium))
            .foregroundStyle(selection.wrappedValue == nil ? Palette.textSecondary : Palette.recovery)
            .frame(minHeight: 44).contentShape(.rect)
        }
        .accessibilityLabel(name)
        .accessibilityValue(selection.wrappedValue.map { $0[keyPath: title] } ?? "Any")
    }

    // MARK: Data

    private var isFiltering: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty || muscle != nil || equipment != nil }
    private var recentExercises: [Exercise] {
        recent.compactMap { id in exercises.first { $0.id == id && !$0.isArchived } }
    }

    private var results: [Exercise] {
        let words = query.lowercased().split(separator: " ")
        return exercises.filter { exercise in
            guard showsArchived || !exercise.isArchived else { return false }
            if let muscle, !(exercise.primaryMuscles + exercise.secondaryMuscles).contains(muscle) { return false }
            if let equipment, exercise.equipment != equipment { return false }
            let text = "\(exercise.name) \(exercise.summary)".lowercased()
            return words.allSatisfy { text.contains($0) }
        }
    }

    private func pick(_ exercise: Exercise) {
        guard mode == .add else {
            onPick([exercise.id])
            return dismiss()
        }
        if let index = picked.firstIndex(of: exercise.id) { picked.remove(at: index) } else { picked.append(exercise.id) }
    }

    private func reload() { Task { await load() } }

    private func load() async {
        guard let services else { return }
        do {
            exercises = try await services.database.exercises().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            let now = services.now()
            let sets = try await services.database.sets(in: DateInterval(start: now.addingTimeInterval(-28 * 86_400), end: now))
            var seen = Set<String>()
            recent = Array(sets.reversed().compactMap { seen.insert($0.exerciseID).inserted ? $0.exerciseID : nil }.prefix(6))
            failed = false
        } catch { failed = true }
        isLoaded = true
    }

    private func archive(_ exercise: Exercise) {
        var changed = exercise
        changed.isArchived.toggle()
        Task {
            do { try await services?.database.save(exercise: changed) } catch { failed = true }
            await load()
        }
    }
}

extension Exercise {
    /// "Chest · Barbell"
    var summary: String { (primaryMuscles.map(\.title) + [equipment.title]).joined(separator: " · ") }
}

/// Creates or changes an exercise. Built-in ones can be adapted as well; their history stays attached.
struct ExerciseEditor: View {
    let exercise: Exercise?
    var suggestedName = ""
    var onSave: (Exercise) -> Void = { _ in }

    @State private var name = ""
    @State private var primary: MuscleGroup = .chest
    @State private var secondary: Set<MuscleGroup> = []
    @State private var equipment: Equipment = .barbell
    @State private var cue = ""
    @State private var failed = false
    @Environment(\.services) private var services
    @Environment(\.dismiss) private var dismiss

    private var trimmed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section { TextField("Name", text: $name) }
                Section {
                    Picker("Main muscle", selection: $primary) { ForEach(MuscleGroup.allCases) { Text($0.title).tag($0) } }
                    Picker("Equipment", selection: $equipment) { ForEach(Equipment.allCases) { Text($0.title).tag($0) } }
                }
                Section("Also works") {
                    ForEach(MuscleGroup.allCases.filter { $0 != primary }) { muscle in
                        Toggle(muscle.title, isOn: Binding { secondary.contains(muscle) } set: { if $0 { secondary.insert(muscle) } else { secondary.remove(muscle) } })
                    }
                }
                Section("Cue or note") { TextField("What to remember while lifting", text: $cue, axis: .vertical).lineLimit(2...6) }
                if failed { Text("The exercise could not be saved. Try again.").foregroundStyle(Palette.caution) }
            }
            .scrollContentBackground(.hidden).screenBackground()
            .navigationTitle(exercise == nil ? "New exercise" : "Edit exercise").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save", action: save).disabled(trimmed.isEmpty) }
            }
        }
        .onAppear {
            guard let exercise else { name = suggestedName; return }
            name = exercise.name
            primary = exercise.primaryMuscles.first ?? .chest
            secondary = Set(exercise.secondaryMuscles + exercise.primaryMuscles.dropFirst())
            equipment = exercise.equipment
            cue = exercise.cue ?? ""
        }
    }

    private func save() {
        let note = cue.trimmingCharacters(in: .whitespacesAndNewlines)
        // An exercise with several main muscles keeps them as long as they stay ticked.
        let main = [primary] + (exercise?.primaryMuscles.dropFirst().filter { secondary.contains($0) && $0 != primary } ?? [])
        let result = Exercise(id: exercise?.id ?? "custom.\(UUID().uuidString.lowercased())", name: trimmed, primaryMuscles: main,
                              secondaryMuscles: MuscleGroup.allCases.filter { secondary.contains($0) && !main.contains($0) }, equipment: equipment,
                              cue: note.isEmpty ? nil : note, isCustom: exercise?.isCustom ?? true, isArchived: exercise?.isArchived ?? false)
        Task {
            do {
                try await services?.database.save(exercise: result)
                onSave(result)
                dismiss()
            } catch { failed = true }
        }
    }
}
