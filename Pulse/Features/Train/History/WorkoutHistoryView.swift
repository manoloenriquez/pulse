import PulseCore
import PulseMetrics
import PulseStore
import SwiftUI

/// Every workout, newest first, by month.
struct WorkoutHistoryView: View {
    @State private var archive: WorkoutArchive?
    @State private var failed = false
    @State private var attempt = 0
    @State private var query = ""
    @State private var activity: ActivityType?
    @State private var logs = false
    @Environment(HistoryStore.self) private var history
    @Environment(Router.self) private var router
    @Environment(\.services) private var services

    var body: some View {
        Group {
            if let archive {
                if archive.entries.isEmpty {
                    EmptyState(symbol: "figure.run", title: "No workouts yet", message: "Workouts you record, log or import appear here.", actionTitle: "Log a workout") { logs = true }
                        .padding(Space.xl)
                } else { list(archive) }
            } else if failed {
                ErrorState(title: "Your workouts could not be loaded", message: "They are still stored on this iPhone.") { attempt += 1 }.padding(Space.xl)
            } else { LoadingState() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenBackground()
        .navigationTitle("Workouts").navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $logs) { WorkoutEditorView(mode: .log(.strength)) { router.push(.workout($0)) } }
        .task(id: [history.revision, attempt]) { await load() }
    }

    private func list(_ archive: WorkoutArchive) -> some View {
        let months = archive.months(query: query, activity: activity)
        return List {
            ForEach(months) { month in
                Section {
                    ForEach(month.entries) { entry in
                        // The system chevron would push the date aside, so the link sits behind the row.
                        WorkoutRow(workout: entry.workout, volume: entry.volume)
                            .background { NavigationLink(value: Route.workout(entry.id)) { EmptyView() }.opacity(0) }
                            .listRowBackground(Color.clear).listRowSeparatorTint(Palette.hairline)
                            .listRowInsets(.init(top: 0, leading: Space.l, bottom: 0, trailing: Space.l))
                    }
                } header: { header(month) }
            }
            if months.isEmpty {
                EmptyState(symbol: "magnifyingglass", title: "Nothing matches", message: "Try another name, exercise or activity.").listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain).listSectionSpacing(0).contentMargins(.top, 0, for: .scrollContent).scrollContentBackground(.hidden)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Name, exercise or note")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Activity", selection: $activity) {
                        Text("All activities").tag(ActivityType?.none)
                        ForEach(archive.activities) { Text($0.title).tag(ActivityType?.some($0)) }
                    }
                } label: {
                    Label(activity?.title ?? "Filter", systemImage: activity == nil ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityIdentifier("history.filter")
            }
        }
    }

    private func header(_ month: WorkoutArchive.Month) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(month.title).font(.headline).foregroundStyle(Palette.textPrimary)
            Spacer()
            Text("\(month.entries.count == 1 ? "1 workout" : "\(month.entries.count) workouts"), \(MetricFormatter.duration(minutes: month.minutes))")
                .font(.subheadline.monospacedDigit()).foregroundStyle(Palette.textSecondary).multilineTextAlignment(.trailing)
        }
        .padding(.vertical, Space.xs)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }

    private func load() async {
        guard let services else { return }
        do {
            archive = try await WorkoutArchive.load(database: services.database, until: services.now().addingTimeInterval(86_400))
            failed = false
        } catch is CancellationError {
        } catch { failed = archive == nil }
    }
}

nonisolated struct WorkoutArchive: Sendable {
    struct Entry: Sendable, Identifiable {
        let workout: Workout
        let volume: Double?
        /// Everything the search looks at, folded for comparison.
        let text: String
        let month: LocalDay
        var id: UUID { workout.id }
    }

    struct Month: Identifiable {
        let id: LocalDay
        var entries: [Entry]
        var minutes: Double { entries.reduce(0) { $0 + $1.workout.activeDuration / 60 } }
        var title: String { id.start(in: .current).formatted(.dateTime.month(.wide).year()) }
    }

    private(set) var entries: [Entry] = []
    private(set) var activities: [ActivityType] = []

    @concurrent static func load(database: PulseDatabase, until end: Date) async throws -> WorkoutArchive {
        let all = DateInterval(start: .init(timeIntervalSince1970: 0), end: end)
        async let workouts = database.workouts(in: all)
        async let sets = database.sets(in: all)
        async let exercises = database.exercises()
        return try await WorkoutArchive(workouts: workouts, sets: sets, exercises: exercises)
    }

    init(workouts: [Workout], sets: [ExerciseSet], exercises: [Exercise]) {
        let names = Dictionary(exercises.map { ($0.id, $0.name) }, uniquingKeysWith: { _, new in new })
        let byWorkout = Dictionary(grouping: sets, by: \.workoutID)
        entries = workouts.sorted { $0.start > $1.start }.map { workout in
            let own = byWorkout[workout.id] ?? []
            let words = [workout.displayTitle, workout.activity.title, workout.notes ?? ""] + Set(own.map(\.exerciseID)).compactMap { names[$0] }
            return Entry(workout: workout, volume: own.isEmpty ? nil : StrengthMath.volume(sets: own), text: Self.folded(words.joined(separator: " ")),
                         month: LocalDay(workout.start, in: TimeZone(identifier: workout.timeZoneIdentifier) ?? .current).startOfMonth)
        }
        let used = Set(workouts.map(\.activity))
        activities = ActivityType.allCases.filter(used.contains)
    }

    func months(query: String, activity: ActivityType?) -> [Month] {
        let words = Self.folded(query).split(separator: " ")
        var result: [Month] = []
        for entry in entries where (activity == nil || entry.workout.activity == activity) && words.allSatisfy({ entry.text.contains($0) }) {
            if result.last?.id == entry.month { result[result.count - 1].entries.append(entry) } else { result.append(Month(id: entry.month, entries: [entry])) }
        }
        return result
    }

    private static func folded(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current) }
}
