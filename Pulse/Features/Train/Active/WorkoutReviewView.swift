import PulseCore
import PulseMetrics
import PulseServices
import SwiftUI

/// The last look before a workout is stored. Nothing ends until Save, so going back loses nothing.
struct WorkoutReviewView: View {
    @State var draft: WorkoutController.Draft
    /// The session ends during the save, before this sheet is gone.
    var onSaving: (Bool) -> Void = { _ in }
    let onSaved: (UUID) -> Void
    let onDiscard: () -> Void

    @State private var title = ""
    @State private var notes = ""
    @State private var bests: [WorkoutAnalysis.Best] = []
    @State private var heartRate: (average: Double, maximum: Double)?
    @State private var savesTemplate = false
    @State private var asksToDiscard = false
    @State private var isSaving = false
    @State private var failed = false
    @Environment(WorkoutController.self) private var workouts
    @Environment(HistoryStore.self) private var history
    @Environment(\.services) private var services
    @Environment(\.metricFormatter) private var formatter
    @Environment(\.dismiss) private var dismiss

    private var workout: Workout { draft.workout }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xxl) {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        TextField("Name", text: $title, prompt: Text(workout.activity.title).foregroundStyle(Palette.textSecondary))
                            .font(.title.weight(.semibold)).foregroundStyle(Palette.textPrimary).submitLabel(.done)
                            .accessibilityLabel("Workout name")
                        Text("\(workout.start.formatted(date: .omitted, time: .shortened)) to \(workout.end.formatted(date: .omitted, time: .shortened))")
                            .font(.subheadline).foregroundStyle(Palette.textSecondary)
                    }
                    summary
                    if !bests.isEmpty { BestList(bests: bests, name: workouts.reference.name) }
                    EffortPicker(value: $draft.workout.perceivedExertion)
                    if workout.activity.supportsDistance, draft.route.isEmpty { distance }
                    VStack(alignment: .leading, spacing: Space.s) {
                        Text("Notes").font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                        TextField("How did it feel?", text: $notes, axis: .vertical).lineLimit(3...8)
                            .padding(Space.m).background(Palette.surface, in: .rect(cornerRadius: Radius.control, style: .continuous))
                    }
                    if workout.activity == .strength, !draft.strength.isEmpty, draft.templateID == nil {
                        Toggle("Save exercises as a template", isOn: $savesTemplate).font(.body).tint(Palette.recovery)
                    }
                    if failed { Text("The workout could not be saved. It is still running, so nothing is lost. Try again.").font(.subheadline).foregroundStyle(Palette.caution) }
                }
                .padding(Space.l)
            }
            .scrollDismissesKeyboard(.interactively)
            .screenBackground()
            .navigationTitle("Review").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Keep going") { dismiss() }.disabled(isSaving).accessibilityIdentifier("finish.back") }
                // Far from Save, so neither is hit by mistake.
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Discard", role: .destructive) { asksToDiscard = true }.tint(Palette.caution).disabled(isSaving).accessibilityIdentifier("finish.discard")
                }
                KeyboardDoneToolbar()
            }
            .safeAreaInset(edge: .bottom) {
                PrimaryActionButton("Save workout", isBusy: isSaving, action: save).accessibilityIdentifier("finish.save").bottomBar()
            }
            .confirmationDialog("Discard this workout?", isPresented: $asksToDiscard, titleVisibility: .visible) {
                Button("Discard workout", role: .destructive, action: onDiscard)
            } message: { Text("Time, route and sets are deleted. Heart rate stays in your day.") }
        }
        .interactiveDismissDisabled(isSaving)
        .task { await prepare() }
    }

    private var summary: some View {
        MetricGrid(spacing: Space.xl) {
            LabeledMetric("Time", value: MetricFormatter.clock(workout.activeDuration), style: .title)
            if let meters = workout.distanceMeters, meters > 0 {
                LabeledMetric("Distance", formatter.distance(meters), style: .title)
                LabeledMetric(workout.activity.usesSpeed ? "Average speed" : "Average pace",
                              formatter.rate(secondsPerMeter: workout.activeDuration / meters, for: workout.activity), style: .title)
            }
            if workout.activity == .strength {
                LabeledMetric("Lifted", formatter.format(draft.strength.volumeKilograms, for: .strengthVolume), style: .title)
                LabeledMetric("Sets", value: "\(draft.strength.completedSetCount)", style: .title)
            }
            if let heartRate {
                LabeledMetric("Average heart rate", value: "\(Int(heartRate.average.rounded()))", unit: "bpm", style: .title)
            }
            if let load = workouts.load {
                LabeledMetric("Strain, estimated", value: "\(Int(load.score.rounded()))", unit: "of 100", style: .title)
            }
        }
    }

    private var distance: some View {
        HStack {
            Text("Distance").font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
            Spacer()
            DistanceField(meters: $draft.workout.distanceMeters)
        }
    }

    private func prepare() async {
        title = workout.title ?? ""
        guard let services else { return }
        await services.recorder.flush()
        let span = DateInterval(start: workout.start.addingTimeInterval(-60), end: workout.end)
        let minutes = (try? await services.database.heartRateMinutes(in: span, priority: history.priority)) ?? []
        heartRate = minutes.heartRateSummary(in: workout.interval, pauses: workout.pauses)
        bests = await WorkoutAnalysis.bests(for: draft.sets, workoutID: workout.id, database: services.database)
    }

    private func save() {
        guard !isSaving else { return }
        isSaving = true
        asksToDiscard = false
        onSaving(true)
        failed = false
        var result = draft
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines), text = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        result.workout.title = name.isEmpty ? nil : name
        result.workout.notes = text.isEmpty ? nil : text
        Task {
            do {
                await services?.recorder.flush()
                try await workouts.save(result)
                if savesTemplate, let services {
                    try? await services.database.save(template: result.strength.template(name: result.workout.displayTitle, updatedAt: services.now()))
                }
                onSaved(result.id)
            } catch {
                failed = true
                isSaving = false
                onSaving(false)
            }
        }
    }
}

/// Typed in the user's unit, kept in metres.
struct DistanceField: View {
    @Binding var meters: Double?
    @Environment(\.metricFormatter) private var formatter

    var body: some View {
        let length = formatter.units.splitMeters
        HStack(alignment: .firstTextBaseline, spacing: Space.xs) {
            NumberField(title: "Distance", value: meters.map { $0 / length }, font: .metric(.body), alignment: .trailing) { meters = $0 > 0 ? $0 * length : nil }
                .frame(minWidth: 80)
            Text(formatter.units == .metric ? "km" : "mi").font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary)
        }
        .frame(maxWidth: 160)
    }
}

/// Bests reached in one workout, stated plainly.
struct BestList: View {
    let bests: [WorkoutAnalysis.Best]
    let name: (String) -> String
    @Environment(\.metricFormatter) private var formatter

    var body: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader("New bests")
            ForEach(bests) { best in
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(name(best.record.exerciseID)).font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary)
                        Text(best.record.kind.title(formatter)).font(.footnote).foregroundStyle(Palette.textSecondary)
                    }
                    Spacer(minLength: Space.s)
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(best.record.formatted(best.record.value, formatter)).font(.metric(.body)).foregroundStyle(Palette.textPrimary)
                        if let before = best.before { Text("was \(best.record.formatted(before, formatter))").font(.footnote.monospacedDigit()).foregroundStyle(Palette.textSecondary) }
                    }
                }
                .padding(.vertical, Space.xs)
                .accessibilityElement(children: .combine)
            }
        }
    }
}

extension PersonalRecord.Kind {
    func title(_ formatter: MetricFormatter) -> String {
        switch self {
        case .heaviestLoad: "Heaviest set"
        case .bestE1RM: "Estimated one-rep max"
        case .mostReps(let weight): weight.map { $0 > 0 ? "Most reps at \(formatter.lifted($0).joined)" : "Most reps" } ?? "Most reps"
        case .sessionVolume: "Most volume in a session"
        }
    }
}

extension PersonalRecord {
    func formatted(_ value: Double, _ formatter: MetricFormatter) -> String {
        switch kind {
        case .heaviestLoad: formatter.lifted(value).joined
        case .bestE1RM: formatter.mass(value, digits: 1).joined
        case .mostReps: "\(Int(value))"
        case .sessionVolume: formatter.format(value, for: .strengthVolume).joined
        }
    }
}
