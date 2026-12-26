import PulseCore
import PulseMetrics
import PulseStore
import SwiftUI

enum SleepEditorTarget: Identifiable, Hashable {
    case add, addNap
    case edit(SleepSession)
    var id: String {
        switch self {
        case .add: "add"
        case .addNap: "nap"
        case .edit(let session): session.id.uuidString
        }
    }
}

/// Adds or corrects a night or a nap. The original recording is kept and comes back if the correction is deleted.
struct SleepEditorView: View {
    let day: LocalDay
    var target: SleepEditorTarget = .add

    @Environment(HistoryStore.self) private var history
    @Environment(\.services) private var services
    @Environment(\.dismiss) private var dismiss
    @State private var start = Date()
    @State private var end = Date()
    @State private var awakeMinutes = 0
    @State private var isNap = false
    @State private var suggestion: DateInterval?
    @State private var error: String?
    @State private var isReady = false
    @State private var confirmsDelete = false

    private var original: SleepSession? { if case .edit(let session) = target { session } else { nil } }
    private var asleepMinutes: Double { end.timeIntervalSince(start) / 60 - Double(awakeMinutes) }
    private var problem: String? {
        if end <= start { return "The end must be after the start." }
        if end.timeIntervalSince(start) > 20 * 3600 { return "That is longer than 20 hours. Check the dates." }
        if end > history.currentDate { return "The end is in the future." }
        if asleepMinutes <= 0 { return "Time awake is longer than the night." }
        return nil
    }

    var body: some View {
        NavigationStack {
            PulseForm {
                if let suggestion, original == nil {
                    Section {
                        Button {
                            withAnimation(.settle) { start = suggestion.start; end = suggestion.end }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Use \(suggestion.start.formatted(date: .omitted, time: .shortened)) to \(suggestion.end.formatted(date: .omitted, time: .shortened))")
                                    .font(.body.weight(.medium))
                                Text("Your heart rate was calm in this period. Adjust it if you were lying awake.")
                                    .font(.footnote).foregroundStyle(Palette.textSecondary)
                            }
                        }
                        .accessibilityIdentifier("sleep.useSuggestion")
                    } header: { Text("Suggested from your heart rate") }
                }
                Section {
                    DatePicker(isNap ? "Started" : "Fell asleep", selection: $start)
                    DatePicker(isNap ? "Ended" : "Woke up", selection: $end)
                    Stepper(value: $awakeMinutes, in: 0...300, step: 5) {
                        LabeledContent("Awake in between", value: awakeMinutes == 0 ? "None" : MetricFormatter.duration(minutes: Double(awakeMinutes)))
                    }
                    Toggle("This was a nap", isOn: $isNap)
                } footer: {
                    if let problem {
                        Text(problem).foregroundStyle(Palette.caution)
                    } else {
                        Text("Asleep for \(MetricFormatter.duration(minutes: asleepMinutes)).")
                    }
                }
                if let original {
                    Section {
                        Button(original.isEstimated ? "Remove this estimate" : original.isUserEdited || original.origin == .manual ? "Delete this entry" : "Hide this recording", role: .destructive) { confirmsDelete = true }
                    } footer: {
                        Text(original.isEstimated ? "Saving replaces the estimate. If another source records this night later, your version stays."
                            : original.origin == .imported && !original.isUserEdited
                            ? "Saving replaces the recording from \(history.sourceName(original.sourceID)) in Pulse. The original stays in Apple Health."
                            : "If another device recorded this night, its version returns after you delete yours.")
                    }
                }
            }
            .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }.disabled(problem != nil || !isReady).accessibilityIdentifier("sleep.save")
                }
            }
            .alert("Could not save", isPresented: Binding { error != nil } set: { if !$0 { error = nil } }) {
                Button("OK") {}
            } message: { Text(error ?? "") }
            .confirmationDialog("Delete this sleep entry?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { Task { await delete() } }
            }
            .task { await prepare() }
        }
    }

    private var title: String {
        switch target {
        case .add: "Add sleep"
        case .addNap: "Add a nap"
        case .edit: "Edit sleep"
        }
    }

    private func prepare() async {
        guard !isReady else { return }
        let zone = history.timeline.timeZone(at: history.timeline.calendarStart(of: day))
        if let original {
            start = original.start
            end = original.end
            awakeMinutes = Self.awakeMinutes(of: original)
            isNap = original.isNap
        } else if target == .addNap {
            isNap = true
            let noon = BedtimeSection.date(on: day, minutes: 14 * 60, in: zone)
            end = min(noon.addingTimeInterval(1800), history.currentDate)
            start = end.addingTimeInterval(-1800)
        } else {
            let profile = history.profile
            end = min(BedtimeSection.date(on: day, minutes: profile.typicalWakeMinutes, in: zone), history.currentDate)
            // A bedtime before noon belongs to the day of waking, for example 00:30.
            let bedDay = profile.typicalBedtimeMinutes < 12 * 60 ? day : day - 1
            start = BedtimeSection.date(on: bedDay, minutes: profile.typicalBedtimeMinutes, in: zone)
            if start >= end { start = end.addingTimeInterval(-profile.sleepGoalMinutes * 60) }
            await suggest()
        }
        isReady = true
    }

    private static func awakeMinutes(of session: SleepSession) -> Int {
        Int(((session.reportedAwakeMinutes ?? session.duration(of: .awake) / 60) / 5).rounded()) * 5
    }

    private func suggest() async {
        guard let services else { return }
        let readings = SleepSuggestion.Window(day: day, timeline: history.timeline, usualWakeMinutes: history.profile.typicalWakeMinutes).readings
        let window = DateInterval(start: readings.start, end: max(readings.start, min(readings.end, history.currentDate)))
        guard let buckets = try? await services.database.heartRateMinutes(in: window, priority: history.priority, singleSource: true) else { return }
        suggestion = SleepSuggestion.night(buckets: buckets, restingHeartRate: history.summary(for: day)?.baselines[.restingHeartRate]?.center)
    }

    private func save() async {
        guard let services else { return }
        let zone = original?.timeZoneIdentifier ?? history.timeline.timeZone(at: end).identifier
        // A correction of an import gets its own identity, so deleting it brings the recording back.
        let isOwnEntry = original?.isUserEdited == true || original?.origin == .manual
        var session = SleepSession(id: isOwnEntry ? original?.id ?? UUID() : UUID(), start: start, end: end, isNap: isNap,
                                   origin: .manual, sourceID: .manual, timeZoneIdentifier: zone,
                                   reportedAwakeMinutes: awakeMinutes == 0 ? nil : Double(awakeMinutes), isUserEdited: true)
        if let original, original.hasStages, start >= original.start, end <= original.end, awakeMinutes == Self.awakeMinutes(of: original) {
            // Trimming a night keeps what was measured inside it.
            session.stages = original.stages.compactMap { stage in
                let lower = max(stage.start, start), upper = min(stage.end, end)
                return lower < upper ? SleepStageInterval(stage: stage.stage, start: lower, end: upper) : nil
            }
            session.reportedAwakeMinutes = nil
        }
        do {
            try await services.database.upsert(source: .manual)
            try await services.database.upsert(sleep: session)
            dismiss()
        } catch { self.error = "Your entry was not saved. Try again." }
    }

    private func delete() async {
        guard let services, let original else { return }
        do {
            try await services.database.deleteSleep(id: original.id)
            dismiss()
        } catch { self.error = "The entry was not deleted. Try again." }
    }
}
