import PulseCore
import PulseMetrics
import PulseServices
import PulseStore
import SwiftUI

/// One exercise over time: estimated maximum, volume, bests and every session.
struct ExerciseDetailView: View {
    let id: String
    /// Off inside sheets, which have nowhere to go.
    var linksToWorkouts = true

    @State private var history: ExerciseHistory?
    @State private var isLoaded = false
    @State private var failed = false
    @State private var attempt = 0
    @State private var isEditing = false
    @State private var shownSessions = 12
    @Environment(HistoryStore.self) private var store
    @Environment(\.services) private var services
    @Environment(\.metricFormatter) private var formatter

    var body: some View {
        Group {
            if let history { content(history) } else if failed {
                ErrorState(title: "The exercise could not be loaded", message: "Your sets are still stored on this iPhone.") { attempt += 1 }.padding(Space.xl)
            } else if isLoaded {
                EmptyState(symbol: "dumbbell", title: "Exercise not found", message: "It may have been removed.").padding(Space.xl)
            } else { LoadingState() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenBackground()
        .navigationTitle(history?.exercise.name ?? "").navigationBarTitleDisplayMode(.inline)
        .task(id: [store.revision, attempt]) { await load() }
    }

    private func content(_ history: ExerciseHistory) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.section) {
                VStack(alignment: .leading, spacing: Space.m) {
                    Text(history.exercise.summary).font(.subheadline).foregroundStyle(Palette.textSecondary)
                    if let cue = history.exercise.cue { Text(cue).font(.body).foregroundStyle(Palette.textPrimary).fixedSize(horizontal: false, vertical: true) }
                }
                if history.sessions.isEmpty {
                    EmptyState(symbol: "dumbbell", title: "No sets yet", message: "Your loads, bests and progress appear here after the first session.")
                } else {
                    if !history.records.isEmpty { bests(history) }
                    trends(history)
                    sessions(history)
                }
            }
            .padding(Space.l).padding(.bottom, Space.xl)
        }
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("Edit") { isEditing = true } } }
        .sheet(isPresented: $isEditing) { ExerciseEditor(exercise: history.exercise) }
    }

    private func bests(_ history: ExerciseHistory) -> some View {
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeader("Bests")
            MetricGrid(spacing: Space.xl) {
                ForEach(history.records) { record in
                    VStack(alignment: .leading, spacing: 3) {
                        Text(record.kind.title(formatter)).font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary)
                        Text(record.formatted(record.value, formatter)).font(.metric(.title2)).foregroundStyle(Palette.textPrimary)
                        Text(record.date.formatted(.dateTime.day().month(.abbreviated).year())).font(.footnote).foregroundStyle(Palette.textSecondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading).accessibilityElement(children: .combine)
                }
            }
        }
    }

    @ViewBuilder private func trends(_ history: ExerciseHistory) -> some View {
        let maxima = history.sessions.reversed().compactMap { session in session.bestE1RM.map { ChartPoint(date: session.date, value: formatter.shownLoad($0)) } }
        let volumes = history.sessions.reversed().filter { $0.volume > 0 }.map { ChartPoint(date: $0.date, value: formatter.shownLoad($0.volume)) }
        let unit = formatter.weight == .kilograms ? "kg" : "lb"
        if maxima.count > 1, let last = maxima.last {
            VStack(alignment: .leading, spacing: Space.m) {
                SectionHeader("Estimated one-rep max", subtitle: "Calculated from your best set of up to 10 reps.")
                InteractiveTimeSeriesChart(points: maxima, color: Palette.recovery, height: 180, format: { "\(Int($0.rounded())) \(unit)" }, caption: "Last session", summaryValue: "\(Int(last.value.rounded())) \(unit)")
            }
            .chartSummary("Estimated one-rep max", maxima, unit: unit)
        }
        if volumes.count > 1, let last = volumes.last {
            VStack(alignment: .leading, spacing: Space.m) {
                SectionHeader("Volume per session")
                InteractiveTimeSeriesChart(points: volumes, color: Palette.strain, height: 160, format: { "\(Int($0.rounded()).formatted()) \(unit)" }, caption: "Last session",
                                           summaryValue: "\(Int(last.value.rounded()).formatted()) \(unit)")
            }
            .chartSummary("Volume per session", volumes, unit: unit)
        }
    }

    private func sessions(_ history: ExerciseHistory) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader("History")
            LazyVStack(spacing: 0) {
                ForEach(history.sessions.prefix(shownSessions)) { session in
                    if linksToWorkouts {
                        NavigationLink(value: Route.workout(session.id)) { row(session) }.buttonStyle(RowButtonStyle())
                    } else { row(session) }
                    RowDivider()
                }
            }
            if history.sessions.count > shownSessions {
                Button("Show more") { shownSessions += 24 }.font(.subheadline.weight(.medium)).foregroundStyle(Palette.recovery).frame(minHeight: 44).contentShape(.rect)
            }
        }
    }

    private func row(_ session: ExerciseHistory.Session) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            HStack(alignment: .firstTextBaseline) {
                Text(session.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year())).font(.subheadline.weight(.medium)).foregroundStyle(Palette.textPrimary)
                Spacer(minLength: Space.s)
                if session.volume > 0 { Text(formatter.format(session.volume, for: .strengthVolume).joined).font(.footnote.monospacedDigit()).foregroundStyle(Palette.textSecondary) }
            }
            ForEach(session.groups, id: \.self) { group in
                Text(group.text(formatter)).font(.subheadline.monospacedDigit()).foregroundStyle(group.isWarmup ? Palette.textSecondary : Palette.textPrimary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, Space.m).contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func load() async {
        guard let services else { return }
        do {
            history = try await ExerciseHistory.load(id: id, database: services.database)
            failed = false
            isLoaded = true
        } catch is CancellationError {
        } catch { failed = history == nil }
    }
}

private extension View {
    func chartSummary(_ title: String, _ points: [ChartPoint], unit: String) -> some View {
        let first = points.first?.value ?? 0, last = points.last?.value ?? 0
        return accessibilityElement(children: .combine).accessibilityLabel(title)
            .accessibilityValue("\(Int(first.rounded())) \(unit) at first, \(Int(last.rounded())) \(unit) in the last session, \(points.count) sessions")
    }
}

extension MetricFormatter {
    /// The number of kilograms in the unit on display, without rounding.
    func shownLoad(_ kilograms: Double) -> Double { weight == .kilograms ? kilograms : kilograms * 2.204_622_621_8 }
}

nonisolated struct ExerciseHistory: Sendable {
    /// Neighbouring sets with the same load, written on one line.
    struct Group: Sendable, Hashable {
        var weight: Double?
        var reps: [Int?]
        var isWarmup: Bool

        @MainActor func text(_ formatter: MetricFormatter) -> String {
            let list = reps.map { $0.map(String.init) ?? "–" }.joined(separator: ", ")
            let load = weight.flatMap { $0 > 0 ? formatter.lifted($0).joined + " × " : nil } ?? ""
            return (isWarmup ? "Warm-up " : "") + load + list + (load.isEmpty ? " reps" : "")
        }
    }

    struct Session: Sendable, Identifiable {
        let id: UUID
        let date: Date
        let groups: [Group]
        let bestE1RM: Double?
        let volume: Double
    }

    let exercise: Exercise
    /// Newest first.
    let sessions: [Session]
    let records: [PersonalRecord]

    @concurrent static func load(id: String, database: PulseDatabase) async throws -> ExerciseHistory? {
        guard let exercise = try await database.exercises().first(where: { $0.id == id }) else { return nil }
        return ExerciseHistory(exercise: exercise, sets: try await database.allCompletedSets(exerciseID: id))
    }

    init(exercise: Exercise, sets: [ExerciseSet]) {
        self.exercise = exercise
        sessions = Dictionary(grouping: sets, by: \.workoutID).map { workout, sets in
            let ordered = sets.sorted { ($0.exerciseOrder, $0.setOrder) < ($1.exerciseOrder, $1.setOrder) }
            var groups: [Group] = []
            for set in ordered {
                let isWarmup = set.kind == .warmup
                if let last = groups.last, last.weight == set.weightKilograms, last.isWarmup == isWarmup { groups[groups.count - 1].reps.append(set.reps) } else {
                    groups.append(Group(weight: set.weightKilograms, reps: [set.reps], isWarmup: isWarmup))
                }
            }
            let working = ordered.filter { $0.kind == .working }
            return Session(id: workout, date: sets.compactMap(\.completedAt).min() ?? .distantPast, groups: groups,
                           bestE1RM: working.compactMap { set in set.reps.flatMap { StrengthMath.e1RM(weightKilograms: set.weightKilograms ?? 0, reps: $0) } }.max(),
                           volume: StrengthMath.volume(sets: ordered))
        }
        .sorted { $0.date > $1.date }
        records = RecordBook.current(StrengthMath.personalRecords(sets: sets))
    }
}
