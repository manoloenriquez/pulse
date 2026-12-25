import PulseCore
import PulseServices
import PulseStore
import SwiftUI

/// Logs a workout after the fact, or corrects a stored one.
struct WorkoutEditorView: View {
    enum Mode: Hashable {
        case log(ActivityType)
        /// A new entry that starts out like an earlier one.
        case copy(Workout, StrengthLog)
        case edit(Workout, StrengthLog)
    }

    let mode: Mode
    var onSaved: (UUID) -> Void = { _ in }

    @State private var workout: Workout?
    @State private var log = StrengthLog()
    @State private var reference: StrengthReference?
    @State private var title = ""
    @State private var notes = ""
    @State private var isDistanceTyped = false
    @State private var isSaving = false
    @State private var failed = false
    @Environment(HistoryStore.self) private var history
    @Environment(\.services) private var services
    @Environment(\.dismiss) private var dismiss

    private var isNew: Bool { if case .edit = mode { false } else { true } }
    /// Values from another app are its own to change. What it left open can be filled in.
    private var recorded: Set<WorkoutMetric> {
        guard let original, original.origin == .imported else { return [] }
        return Set(WorkoutMetric.allCases.filter { original[$0] != nil })
    }
    private var original: Workout? { if case .edit(let workout, _) = mode { workout } else { nil } }

    var body: some View {
        NavigationStack {
            ScrollView {
                if let binding = Binding($workout) {
                    form(binding).padding(Space.l)
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .screenBackground()
            .navigationTitle(isNew ? "Log a workout" : "Edit workout").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: save).fontWeight(.semibold).disabled(isSaving || (workout?.activeDuration ?? 0) < 60)
                        .accessibilityIdentifier("editor.save")
                }
                KeyboardDoneToolbar()
            }
        }
        .interactiveDismissDisabled(isSaving)
        .task { await prepare() }
    }

    private func form(_ workout: Binding<Workout>) -> some View {
        VStack(alignment: .leading, spacing: Space.xxl) {
            if failed { Text("The workout could not be saved. Try again.").font(.subheadline).foregroundStyle(Palette.caution) }
            VStack(spacing: 0) {
                row("Activity") {
                    Picker("Activity", selection: workout.activity) {
                        ForEach(ActivityType.groups, id: \.group) { group, activities in
                            Section(group.title) { ForEach(activities) { Text($0.title).tag($0) } }
                        }
                    }
                    // The menu keeps space at its end; the value lines up with the rows below without it.
                    .tint(Palette.textPrimary).padding(.trailing, -Space.m)
                }
                RowDivider()
                row("Name") {
                    TextField("Name", text: $title, prompt: Text(workout.wrappedValue.activity.title).foregroundStyle(Palette.textSecondary))
                        .multilineTextAlignment(.trailing).submitLabel(.done)
                }
                RowDivider()
                WorkoutTimeRows(workout: workout, original: original)
                if workout.wrappedValue.activity.hasDistance {
                    RowDivider()
                    row("Distance") {
                        if original?.origin == .imported {
                            DistanceText(meters: workout.wrappedValue.distanceMeters)
                        } else {
                            DistanceField(meters: Binding { workout.wrappedValue.distanceMeters } set: { workout.wrappedValue.distanceMeters = $0; isDistanceTyped = true })
                        }
                    }
                }
                if !SportFields.metrics(for: workout.wrappedValue, except: recorded).isEmpty {
                    RowDivider()
                    SportFields(workout: workout, except: recorded)
                }
            }
            if original?.origin == .imported {
                Text("Times and distance come from the app that recorded this workout. Everything else is yours to change.")
                    .font(.footnote).foregroundStyle(Palette.textSecondary).padding(.top, -Space.l)
            }
            if workout.wrappedValue.activity == .strength, let reference {
                VStack(alignment: .leading, spacing: Space.l) {
                    SectionHeader("Exercises", subtitle: log.isEmpty ? "Every set you list counts as done." : nil)
                    StrengthLogEditor(log: log, reference: reference, isLive: false, edit: { $0(&log) },
                                      onAdd: { ids in Task { await add(ids) } }, onReplace: { item, id in Task { await replace(item, with: id) } })
                }
            }
            EffortPicker(value: workout.perceivedExertion)
            VStack(alignment: .leading, spacing: Space.s) {
                Text("Notes").font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                TextField("Notes", text: $notes, prompt: Text("Anything worth remembering").foregroundStyle(Palette.textSecondary), axis: .vertical).lineLimit(3...10)
                    .padding(Space.m).background(Palette.surface, in: .rect(cornerRadius: Radius.control, style: .continuous))
            }
        }
    }

    private func row(_ title: String, @ViewBuilder content: () -> some View) -> some View {
        HStack {
            Text(title).font(.body).foregroundStyle(Palette.textPrimary).accessibilityHidden(true)
            Spacer(minLength: Space.m)
            content()
        }
        .frame(minHeight: 52)
    }

    private func prepare() async {
        guard workout == nil, let services else { return }
        let now = services.now()
        var draft: Workout
        switch mode {
        case .log(let activity):
            draft = Workout(activity: activity, start: now.addingTimeInterval(-3600), end: now, timeZoneIdentifier: history.timeline.timeZone(at: now).identifier,
                            origin: .manual, sourceID: .manual)
        case .copy(let workout, let sets):
            draft = Workout(activity: workout.activity, title: workout.title, start: now.addingTimeInterval(-workout.activeDuration), end: now,
                            timeZoneIdentifier: history.timeline.timeZone(at: now).identifier, origin: .manual, sourceID: .manual,
                            distanceMeters: workout.distanceMeters)
            log = sets.repeated()
        case .edit(let workout, let sets):
            draft = workout
            log = sets
        }
        // Whole minutes read better in the pickers. An existing workout keeps its seconds.
        if isNew { draft.end = draft.start.addingTimeInterval((draft.elapsedDuration / 60).rounded() * 60) }
        title = draft.title ?? ""
        notes = draft.notes ?? ""
        workout = draft
        let reference = StrengthReference(database: services.database)
        await reference.loadLibrary()
        await reference.loadPrevious(log.items.map(\.exerciseID), excluding: draft.id, before: draft.start)
        self.reference = reference
    }

    private func add(_ ids: [String]) async {
        guard let reference, let workout else { return }
        await reference.loadLibrary()
        await reference.loadPrevious(ids, excluding: workout.id, before: workout.start)
        for id in ids { log.add(.init(exerciseID: id, sets: PreviousPerformance.plan(from: reference.previous[id] ?? []))) }
    }

    private func replace(_ item: UUID, with id: String) async {
        guard let reference, let old = log.item(item) else { return }
        await reference.loadLibrary()
        // The sets were done; only the name of the exercise was wrong.
        var items = log.items
        guard let index = items.firstIndex(where: { $0.id == item }) else { return }
        items[index] = .init(id: old.id, exerciseID: id, supersetGroup: old.supersetGroup, restSeconds: old.restSeconds, targetReps: old.targetReps, sets: old.sets)
        log = StrengthLog(items: items)
    }

    private func save() {
        guard var result = workout, let services else { return }
        // A number still being typed is written when the field loses focus.
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        isSaving = true
        failed = false
        Task {
            await Task.yield()
            result = workout ?? result
            let name = title.trimmingCharacters(in: .whitespacesAndNewlines), text = notes.trimmingCharacters(in: .whitespacesAndNewlines)
            result.title = name.isEmpty ? nil : name
            result.notes = text.isEmpty ? nil : text
            result.measurePool()
            do {
                let stored = try await WorkoutEdit(workout: result, original: original, log: log, isDistanceTyped: isDistanceTyped)
                    .save(to: services.database, priority: history.priority)
                if isNew { await services.health.export(stored) }
                dismiss()
                onSaved(stored.id)
            } catch {
                failed = true
                isSaving = false
            }
        }
    }
}

/// When it was. New entries take a length; recorded ones can be trimmed.
private struct WorkoutTimeRows: View {
    @Binding var workout: Workout
    let original: Workout?
    @Environment(HistoryStore.self) private var history

    var body: some View {
        Group {
            if let original, original.origin == .imported {
                fixed("Start", original.start)
                RowDivider()
                fixed("End", original.end)
            } else if let original, original.origin == .tracked {
                DatePicker("Start", selection: Binding { workout.start } set: { workout.start = min(max($0, original.start), workout.end) },
                           in: original.start...max(original.start, workout.end)).frame(minHeight: 52)
                RowDivider()
                DatePicker("End", selection: Binding { workout.end } set: { workout.end = max(min($0, original.end), workout.start) },
                           in: workout.start...max(workout.start, original.end)).frame(minHeight: 52)
            } else {
                DatePicker("Start", selection: Binding { workout.start } set: { start in
                    let length = workout.elapsedDuration
                    workout.start = start
                    workout.end = start.addingTimeInterval(length)
                }, in: ...max(history.currentDate, workout.start)).frame(minHeight: 52)
                RowDivider()
                HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
                    Text("Duration").font(.body)
                    Spacer(minLength: Space.m)
                    length("Hours", unit: "h", value: total / 60) { setLength(hours: $0, minutes: total % 60) }
                    length("Minutes", unit: "min", value: total % 60) { setLength(hours: total / 60, minutes: $0) }
                }
                .frame(minHeight: 52)
            }
        }
        .foregroundStyle(Palette.textPrimary)
        .environment(\.timeZone, workout.timeZone)
    }

    private var total: Int { Int((workout.elapsedDuration / 60).rounded()) }

    private func setLength(hours: Int, minutes: Int) {
        workout.end = workout.start.addingTimeInterval(TimeInterval(min(max(hours * 60 + minutes, 1), 24 * 60) * 60))
    }

    private func length(_ title: String, unit: String, value: Int, set: @escaping (Int) -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            NumberField(title: title, value: Double(value), maximumFractionDigits: 0, font: .metric(.body), alignment: .trailing) { set(Int($0)) }
                .frame(width: 48, height: 44)
            Text(unit).font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary)
        }
    }

    private func fixed(_ title: String, _ date: Date) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(date.formatted(style)).foregroundStyle(Palette.textSecondary)
        }
        .frame(minHeight: 52).accessibilityElement(children: .combine)
    }

    private var style: Date.FormatStyle {
        var style = Date.FormatStyle(date: .abbreviated, time: .shortened)
        style.timeZone = workout.timeZone
        return style
    }
}

private struct DistanceText: View {
    let meters: Double?
    @Environment(\.metricFormatter) private var formatter
    var body: some View { Text(meters.map { formatter.distance($0).joined } ?? "Not recorded").foregroundStyle(Palette.textSecondary) }
}

/// Turns an edited form into records that agree with each other.
nonisolated struct WorkoutEdit: Sendable {
    var workout: Workout
    var original: Workout?
    var log: StrengthLog
    var isDistanceTyped = false

    /// Set rows, all counted as done. Times stay inside the workout.
    var sets: [ExerciseSet] {
        guard workout.activity == .strength else { return [] }
        var done = log
        for entry in log.items.flatMap(\.sets) {
            // Times of a manual entry are not measured, so they follow the workout when it is moved.
            let date = workout.origin == .manual ? workout.end : min(max(entry.completedAt ?? workout.end, workout.start), workout.end)
            done.complete(entry.id, at: date)
        }
        return done.exerciseSets(workoutID: workout.id)
    }

    private static let fromRoute: [WorkoutMetric] = [.elevationLoss, .maximumSpeed, .runs, .descentTime, .liftTime]

    var isTrimmed: Bool { original.map { $0.start != workout.start || $0.end != workout.end } ?? true }

    /// A recording is read differently for another sport: on skis the lifts do not count.
    private var changesSport: Bool { workout.origin == .tracked && original.map { $0.activity != workout.activity } == true }

    @concurrent func save(to database: PulseDatabase, priority: SourcePriority) async throws -> Workout {
        var result = workout
        result.pauses = workout.pauses.compactMap { $0.intersection(with: workout.interval) }.filter { $0.duration > 0 }
        var kept: [RoutePoint]?
        if isTrimmed || changesSport {
            // Positions outside the new times are removed, not just hidden.
            let stored = try await database.route(for: result.id)
            let route = stored.filter { $0.timestamp >= result.start && $0.timestamp <= result.end }
            kept = route
            // Also when no position is left: what was measured from the others is no longer true.
            if !stored.isEmpty {
                let track = RouteTrack(stored: route, start: result.start, pauses: result.pauses, activity: result.activity)
                let typed = result.distanceMeters
                for metric in Self.fromRoute where result[metric] == original?[metric] { result[metric] = nil }
                (result.distanceMeters, result.elevationGainMeters) = (nil, nil)
                track.describe(&result)
                if isDistanceTyped { result.distanceMeters = typed }
            }
            let span = DateInterval(start: result.start.addingTimeInterval(-60), end: result.end)
            let summary = try await database.heartRateMinutes(in: span, priority: priority).heartRateSummary(in: result.interval, pauses: result.pauses)
            // Steps belong to the old times, unless they were typed in just now.
            if original != nil {
                for metric in [WorkoutMetric.steps, .averageCadence] where result[metric] == original?[metric] { result[metric] = nil }
                if result.origin == .tracked, result.activity.profile.countsSteps, result[.steps] == nil, StepCounter.isAllowed,
                   let steps = await StepCounter.count(in: result.activeIntervals) { result.add(steps) }
            }
            result.averageHeartRate = summary?.average
            result.maximumHeartRate = summary?.maximum
        }
        if !result.activity.hasDistance { result.distanceMeters = nil }
        // A score belongs to the sport it was entered for.
        if let original, original.activity != result.activity {
            for metric in WorkoutMetric.allCases where !result.activity.profile.metrics.contains(metric) { result[metric] = nil }
        }
        try await database.save(workout: result, sets: sets, route: kept)
        return result
    }
}
