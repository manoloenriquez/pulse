import PulseCore
import PulseServices
import SwiftUI

struct WorkoutDetailView: View {
    let id: UUID

    private enum Phase { case loading, missing, failed, ready(WorkoutAnalysis) }
    private enum Sheet: Identifiable {
        case edit, copy, map, exercise(String)
        var id: String { if case .exercise(let id) = self { id } else { String(describing: self) } }
    }

    @State private var phase = Phase.loading
    @State private var sheet: Sheet?
    @State private var asksToDelete = false
    @State private var asksForTemplate = false
    @State private var templateName = ""
    @State private var notice: String?
    @State private var attempt = 0
    @Environment(HistoryStore.self) private var history
    @Environment(WorkoutController.self) private var workouts
    @Environment(Router.self) private var router
    @Environment(\.services) private var services
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            switch phase {
            case .loading: LoadingState()
            case .missing: EmptyState(symbol: "figure.run", title: "Workout not found", message: "It may have been deleted.").padding(Space.xl)
            case .failed: ErrorState(title: "The workout could not be loaded", message: "Your data is still stored on this iPhone.") { attempt += 1 }.padding(Space.xl)
            case .ready(let analysis): content(analysis)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenBackground()
        .navigationBarTitleDisplayMode(.inline)
        .task(id: [history.revision, attempt]) { await load() }
        .alert(notice ?? "", isPresented: Binding { notice != nil } set: { if !$0 { notice = nil } }) { Button("OK") {} }
    }

    private func content(_ analysis: WorkoutAnalysis) -> some View {
        ScrollView {
            WorkoutReport(analysis: analysis, openMap: { sheet = .map }, openExercise: { sheet = .exercise($0) }, edit: { sheet = .edit })
                .padding(.horizontal, Space.l).padding(.bottom, Space.section)
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { menu(analysis) }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .edit: WorkoutEditorView(mode: .edit(analysis.workout, analysis.log))
            case .copy: WorkoutEditorView(mode: .copy(analysis.workout, analysis.log)) { router.push(.workout($0)) }
            case .map: RouteMapSheet(title: analysis.workout.displayTitle, segments: analysis.route)
            case .exercise(let id):
                NavigationStack {
                    ExerciseDetailView(id: id, linksToWorkouts: false)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { self.sheet = nil } } }
                }
            }
        }
        .confirmationDialog("Delete this workout?", isPresented: $asksToDelete, titleVisibility: .visible) {
            Button("Delete workout", role: .destructive, action: delete)
        } message: { Text(deletionMessage(analysis.workout)) }
        .alert("Save as template", isPresented: $asksForTemplate) {
            TextField("Name", text: $templateName)
            Button("Save") { saveTemplate(analysis.log) }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Exercises, sets and loads are kept.") }
    }

    private func menu(_ analysis: WorkoutAnalysis) -> some View {
        Menu("Options", systemImage: "ellipsis") {
            Button("Edit", systemImage: "pencil") { sheet = .edit }
            if analysis.workout.activity.supportsLiveTracking {
                Button("Do it again now", systemImage: "play") { startAgain(analysis.workout) }
            }
            Button("Log a copy", systemImage: "plus.square.on.square") { sheet = .copy }
            if !analysis.log.isEmpty {
                Button("Save as template", systemImage: "list.bullet.rectangle") { templateName = analysis.workout.displayTitle; asksForTemplate = true }
            }
            Section { Button("Delete workout", systemImage: "trash", role: .destructive) { asksToDelete = true } }
        }
        .accessibilityIdentifier("workout.options")
    }

    private func deletionMessage(_ workout: Workout) -> String {
        if workout.origin == .imported, workout.sourceID == workout.fileSourceID {
            return "It is removed from Pulse only. You can import the file again. Heart rate stays in your day."
        }
        if workout.origin == .imported { return "It is removed from Pulse only. The original stays in Apple Health, and Pulse may import it again if you reconnect." }
        return workout.exportedHealthKitID == nil ? "This cannot be undone. Heart rate stays in your day."
            : "This cannot be undone. The copy in Apple Health stays there until you delete it in the Health app."
    }

    private func load() async {
        guard let services else { return }
        do {
            let stored = try await services.database.workout(id: id)
            let day = stored.map { history.timeline.day(for: $0.start) } ?? history.today
            await history.ensure(DayRange(day - 14, day))
            // The most recent resting heart rate up to that day.
            let resting = (0...14).lazy.compactMap { history.summary(for: day - $0)?.values[.restingHeartRate] }.first
            let analysis = try await WorkoutAnalysis.load(id: id, database: services.database, profile: history.profile, restingHeartRate: resting, priority: history.priority)
            guard !Task.isCancelled else { return }
            phase = analysis.map(Phase.ready) ?? .missing
        } catch is CancellationError {
        } catch {
            if case .ready = phase { return }
            phase = .failed
        }
    }

    private func startAgain(_ workout: Workout) {
        guard !workouts.needsDecision else { router.showsActiveWorkout = true; return }
        guard !workouts.isActive else { notice = "Finish the workout in progress first."; return }
        Task {
            await workouts.start(repeating: workout)
            router.showsActiveWorkout = true
        }
    }

    private func saveTemplate(_ log: StrengthLog) {
        let name = templateName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let services else { return }
        Task {
            do {
                try await services.database.save(template: log.template(name: name.isEmpty ? "Strength" : name, updatedAt: services.now()))
                notice = "Saved. You find it on the Train tab."
            } catch { notice = "The template could not be saved." }
        }
    }

    private func delete() {
        guard let services else { return }
        Task {
            do {
                try await services.database.deleteWorkout(id: id)
                dismiss()
            } catch { notice = "The workout could not be deleted." }
        }
    }
}

/// The report itself, without navigation or storage.
struct WorkoutReport: View {
    let analysis: WorkoutAnalysis
    var openMap: () -> Void = {}
    var openExercise: (String) -> Void = { _ in }
    var edit: () -> Void = {}
    @Environment(HistoryStore.self) private var history
    @Environment(\.metricFormatter) private var formatter

    private var workout: Workout { analysis.shown }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            VStack(alignment: .leading, spacing: Space.xl) {
                header
                if !analysis.route.isEmpty { map }
                numbers
            }
            if !analysis.bests.isEmpty { BestList(bests: analysis.bests) { analysis.exercises[$0]?.name ?? "Removed exercise" } }
            if !analysis.log.isEmpty { strength }
            if !analysis.runs.isEmpty {
                VStack(alignment: .leading, spacing: Space.m) {
                    SectionHeader("Runs")
                    RunTable(runs: analysis.runs, timeZone: workout.timeZone)
                }
            }
            if !analysis.splits.isEmpty {
                VStack(alignment: .leading, spacing: Space.m) {
                    SectionHeader("Splits")
                    SplitTable(splits: analysis.splits, activity: workout.activity)
                }
            }
            charts
            if let strain = analysis.strain {
                VStack(alignment: .leading, spacing: Space.m) {
                    SectionHeader("Heart rate zones")
                    HeartRateZoneChart(zoneSeconds: strain.zoneSeconds, zones: analysis.zones)
                }
            }
            notes
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(workout.displayTitle).font(.largeTitle.weight(.semibold)).foregroundStyle(Palette.textPrimary).accessibilityAddTraits(.isHeader)
            Text(when).font(.subheadline).foregroundStyle(Palette.textSecondary)
            Text(source).font(.subheadline).foregroundStyle(Palette.textSecondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var when: String {
        var day = Date.FormatStyle.dateTime.weekday(.wide).day().month(.wide), time = Date.FormatStyle(date: .omitted, time: .shortened)
        day.timeZone = workout.timeZone
        time.timeZone = workout.timeZone
        return "\(workout.start.formatted(day)), \(workout.start.formatted(time)) to \(workout.end.formatted(time))"
    }

    private var source: String {
        let kind = workout.title == nil || workout.title == workout.activity.title ? "" : "\(workout.activity.title). "
        let origin = switch workout.origin {
        case .tracked: "Recorded with Pulse"
        case .manual: "Entered by you"
        case .imported: "Imported from \(workout.sourceID == .healthKitMerged ? "Apple Health" : history.sourceName(workout.sourceID))"
        }
        let file = workout.origin != .imported || workout.sourceID != workout.fileSourceID ? workout.fileSourceID.map { ", completed from \(history.sourceName($0))" } ?? "" : ""
        return kind + origin + file
    }

    private var map: some View {
        Button(action: openMap) {
            RouteMap(segments: analysis.route).equatable().allowsHitTesting(false).frame(height: 240)
                .clipShape(.rect(cornerRadius: Radius.card, style: .continuous))
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityLabel("Map of the route").accessibilityHint("Opens the map full screen")
    }

    private var numbers: some View {
        MetricGrid(spacing: Space.xl) {
            LabeledMetric("Active time", value: MetricFormatter.clock(workout.activeDuration), style: .title)
            if let meters = workout.distanceMeters, meters > 0 {
                LabeledMetric("Distance", formatter.distance(meters), style: .title)
                if let rate = workout.averageRate, let style = workout.activity.profile.rate {
                    LabeledMetric(style.averageTitle, formatter.rate(secondsPerMeter: rate, for: workout.activity))
                }
            }
            SportMetrics(workout: workout)
            if !analysis.log.isEmpty {
                LabeledMetric("Lifted", formatter.format(analysis.log.volumeKilograms, for: .strengthVolume), style: .title)
                LabeledMetric("Sets", value: "\(analysis.log.completedSetCount)")
            }
            if let strain = analysis.strain { LabeledMetric("Strain", value: "\(Int(strain.score.rounded()))", unit: "of 100") }
            if let average = workout.averageHeartRate { LabeledMetric("Average heart rate", value: "\(Int(average.rounded()))", unit: "bpm") }
            if let maximum = workout.maximumHeartRate { LabeledMetric("Highest heart rate", value: "\(Int(maximum.rounded()))", unit: "bpm") }
            if let climb = workout.elevationGainMeters { LabeledMetric("Climb", formatter.elevation(climb)) }
            if let energy = workout.activeEnergyKilocalories { LabeledMetric("Active energy", formatter.format(energy, for: .activeEnergy)) }
            if workout.elapsedDuration - workout.activeDuration >= 1 { LabeledMetric("Paused", value: MetricFormatter.clock(workout.elapsedDuration - workout.activeDuration)) }
            if let effort = workout.perceivedExertion { LabeledMetric("Effort", value: "\(Int(effort))", unit: Effort.title(effort).lowercased()) }
        }
    }

    private var strength: some View {
        VStack(alignment: .leading, spacing: Space.l) {
            SectionHeader("Exercises")
            ForEach(analysis.log.items) { item in
                StrengthItemSummary(item: item, name: analysis.exercises[item.exerciseID]?.name ?? "Removed exercise") { openExercise(item.exerciseID) }
            }
        }
    }

    private var charts: some View {
        VStack(alignment: .leading, spacing: Space.section) {
            if analysis.speed.count > 2 {
                chart((workout.activity.profile.rate ?? .speed).title, analysis.speed, color: Palette.strain, summary: averageRate, caption: "Higher is faster") {
                    $0 > 0.05 ? formatter.rate(secondsPerMeter: 1 / $0, for: workout.activity).value : "–"
                }
            }
            if analysis.heartRate.count > 2 {
                chart("Heart rate", analysis.heartRate, color: Palette.heart, summary: workout.averageHeartRate.map { "\(Int($0.rounded())) bpm" } ?? "", caption: "Average") { "\(Int($0.rounded()))" }
            }
            if analysis.elevation.count > 2 {
                chart("Elevation", analysis.elevation, color: Palette.textSecondary, summary: (isDownhill ? workout[.elevationLoss] : workout.elevationGainMeters).map { formatter.elevation($0).joined } ?? "", caption: isDownhill ? "Total descent" : "Total climb") {
                    formatter.elevation($0).value
                }
            }
        }
    }

    private var isDownhill: Bool { workout.activity.profile.isDownhill }

    private var averageRate: String {
        workout.averageRate.map { formatter.rate(secondsPerMeter: $0, for: workout.activity).joined } ?? ""
    }

    private func chart(_ title: String, _ points: [WorkoutAnalysis.Point], color: Color, summary: String, caption: String, format: @escaping (Double) -> String) -> some View {
        var time = Date.FormatStyle(date: .omitted, time: .shortened)
        time.timeZone = workout.timeZone
        let values = points.map(\.value)
        return VStack(alignment: .leading, spacing: Space.m) {
            SectionHeader(title)
            InteractiveTimeSeriesChart(points: points.map { ChartPoint(date: $0.date, value: $0.value, low: $0.low, high: $0.high, segment: $0.segment) },
                                       color: color, domain: workout.start...max(workout.end, workout.start.addingTimeInterval(1)), height: 180, format: format,
                                       dateFormat: time, caption: caption, summaryValue: summary)
                .environment(\.timeZone, workout.timeZone)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue("Between \(format(values.min() ?? 0)) and \(format(values.max() ?? 0)). \(caption): \(summary)")
    }

    @ViewBuilder private var notes: some View {
        if let text = workout.notes {
            VStack(alignment: .leading, spacing: Space.s) {
                SectionHeader("Notes")
                Text(text).font(.body).foregroundStyle(Palette.textPrimary).textSelection(.enabled)
            }
        } else {
            Button(workout.perceivedExertion == nil ? "Add effort and notes" : "Add notes", action: edit).buttonStyle(SecondaryButtonStyle())
        }
    }
}

/// One exercise of a finished workout: its name and every set on one line each.
private struct StrengthItemSummary: View {
    let item: StrengthLog.Item
    let name: String
    let open: () -> Void
    @Environment(\.metricFormatter) private var formatter

    var body: some View {
        Button(action: open) {
            VStack(alignment: .leading, spacing: Space.xs) {
                HStack(alignment: .firstTextBaseline) {
                    Text(name).font(.body.weight(.semibold)).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.leading)
                    Spacer(minLength: Space.s)
                    if item.supersetGroup != nil { Text("Superset").font(.footnote).foregroundStyle(Palette.strain) }
                }
                ForEach(Array(item.sets.enumerated()), id: \.element.id) { index, entry in
                    HStack(alignment: .firstTextBaseline) {
                        Text(entry.kind == .warmup ? "Warm-up" : "Set \(item.sets.prefix(index + 1).count { $0.kind == .working })").foregroundStyle(Palette.textSecondary)
                            .frame(minWidth: 76, alignment: .leading)
                        Text(formatter.set(weight: entry.weightKilograms, reps: entry.reps)).monospacedDigit()
                            .foregroundStyle(entry.kind == .warmup ? Palette.textSecondary : Palette.textPrimary)
                        Spacer(minLength: Space.s)
                        if let effort = entry.effortText { Text(effort).foregroundStyle(Palette.textSecondary) }
                    }
                    .font(.subheadline)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows the history of this exercise")
    }
}

extension StrengthLog.Entry {
    var effortText: String? {
        if let rpe { return "RPE \(rpe.formatted(.number.precision(.fractionLength(0...1))))" }
        return repsInReserve.map { "\($0) in reserve" }
    }
}
