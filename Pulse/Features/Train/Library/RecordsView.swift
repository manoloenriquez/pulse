import PulseCore
import PulseMetrics
import PulseStore
import SwiftUI

/// The best of every exercise, one kind at a time.
struct RecordsView: View {
    @State private var book: RecordBook?
    @State private var failed = false
    @State private var attempt = 0
    @State private var kind = RecordBook.Category.maximum
    @State private var query = ""
    @Environment(HistoryStore.self) private var history
    @Environment(\.services) private var services
    @Environment(\.metricFormatter) private var formatter

    var body: some View {
        Group {
            if let book {
                if book.entries.isEmpty {
                    EmptyState(symbol: "dumbbell", title: "No records yet", message: "Your best sets appear here once you have logged a strength workout.").padding(Space.xl)
                } else { list(book) }
            } else if failed {
                ErrorState(title: "Records could not be loaded", message: "Your sets are still stored on this iPhone.") { attempt += 1 }.padding(Space.xl)
            } else { LoadingState() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .screenBackground()
        .navigationTitle("Records").navigationBarTitleDisplayMode(.inline)
        .task(id: [history.revision, attempt]) { await load() }
    }

    private func list(_ book: RecordBook) -> some View {
        let entries = book.entries.filter { $0.category == kind && (query.isEmpty || $0.name.localizedStandardContains(query)) }
        return ScrollView {
            VStack(alignment: .leading, spacing: Space.l) {
                Picker("Kind", selection: $kind) { ForEach(RecordBook.Category.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented)
                Text(kind.explanation).font(.subheadline).foregroundStyle(Palette.textSecondary).fixedSize(horizontal: false, vertical: true)
                if entries.isEmpty {
                    EmptyState(symbol: "magnifyingglass", title: "Nothing here", message: query.isEmpty ? "No exercise has a record of this kind yet." : "Try another name.")
                }
                LazyVStack(spacing: 0) {
                    ForEach(entries) { entry in
                        NavigationLink(value: Route.exercise(entry.record.exerciseID)) { row(entry) }.buttonStyle(RowButtonStyle())
                        if entry.id != entries.last?.id { RowDivider() }
                    }
                }
            }
            .padding(Space.l)
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Exercise")
    }

    private func row(_ entry: RecordBook.Entry) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.name).font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.leading)
                Text(detail(entry)).font(.footnote).foregroundStyle(Palette.textSecondary)
            }
            Spacer(minLength: Space.s)
            Text(value(entry)).font(.metric(.body)).foregroundStyle(Palette.textPrimary)
        }
        .padding(.vertical, Space.m).contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private func value(_ entry: RecordBook.Entry) -> String {
        let text = entry.record.formatted(entry.record.value, formatter)
        return entry.category == .reps ? "\(text) reps" : text
    }

    private func detail(_ entry: RecordBook.Entry) -> String {
        let date = entry.record.date.formatted(.dateTime.day().month(.abbreviated).year())
        if case .mostReps(let weight?) = entry.record.kind, weight > 0 { return "At \(formatter.lifted(weight).joined), \(date)" }
        return date
    }

    private func load() async {
        guard let services else { return }
        do {
            book = try await RecordBook.load(database: services.database, until: services.now().addingTimeInterval(86_400))
            failed = false
        } catch is CancellationError {
        } catch { failed = book == nil }
    }
}

nonisolated struct RecordBook: Sendable {
    enum Category: CaseIterable, Sendable {
        case maximum, load, reps, volume

        var title: String {
            switch self {
            case .maximum: "Est. max"
            case .load: "Heaviest"
            case .reps: "Reps"
            case .volume: "Volume"
            }
        }

        var explanation: String {
            switch self {
            case .maximum: "Estimated one-rep max, calculated from your best set of up to 10 reps."
            case .load: "The heaviest load you completed in a working set."
            case .reps: "The most reps in one working set, at any load."
            case .volume: "The most weight moved in one session, as reps times load."
            }
        }

        init(_ kind: PersonalRecord.Kind) {
            self = switch kind {
            case .bestE1RM: .maximum
            case .heaviestLoad: .load
            case .mostReps: .reps
            case .sessionVolume: .volume
            }
        }
    }

    struct Entry: Sendable, Identifiable {
        let name: String
        let category: Category
        let record: PersonalRecord
        var id: String { record.id }
    }

    let entries: [Entry]

    @concurrent static func load(database: PulseDatabase, until end: Date) async throws -> RecordBook {
        async let sets = database.sets(in: DateInterval(start: .init(timeIntervalSince1970: 0), end: end))
        async let exercises = database.exercises()
        return try await RecordBook(sets: sets, exercises: exercises)
    }

    init(sets: [ExerciseSet], exercises: [Exercise]) {
        let names = Dictionary(exercises.map { ($0.id, $0.name) }, uniquingKeysWith: { _, new in new })
        entries = Self.current(StrengthMath.personalRecords(sets: sets))
            .map { Entry(name: names[$0.exerciseID] ?? "Removed exercise", category: Category($0.kind), record: $0) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// One standing record per exercise and category. For reps the highest count wins, and the heavier load among equals.
    static func current(_ records: [PersonalRecord]) -> [PersonalRecord] {
        struct Key: Hashable { let exercise: String; let category: Category }
        func load(_ record: PersonalRecord) -> Double { if case .mostReps(let weight) = record.kind { weight ?? 0 } else { 0 } }
        var best: [Key: PersonalRecord] = [:]
        for record in records {
            let key = Key(exercise: record.exerciseID, category: Category(record.kind))
            if let old = best[key], (old.value, load(old)) >= (record.value, load(record)) { continue }
            best[key] = record
        }
        return Category.allCases.flatMap { category in
            best.filter { $0.key.category == category }.values.sorted { $0.exerciseID < $1.exerciseID }
        }
    }
}
