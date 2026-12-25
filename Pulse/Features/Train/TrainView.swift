import PulseCore
import PulseMetrics
import PulseServices
import PulseStore
import SwiftUI

/// The Train tab: today's guide, a start button, and what you did lately.
struct TrainView: View {
    private enum Sheet: Identifiable {
        case template(WorkoutTemplate), newTemplate, library, log
        var id: String { if case .template(let template) = self { template.id.uuidString } else { String(describing: self) } }
    }

    @State private var overview: TrainOverview?
    @State private var failed = false
    @State private var attempt = 0
    @State private var sheet: Sheet?
    @State private var opensWorkout = false
    @State private var notice: String?
    @State private var picksFiles = false
    @State private var files = WorkoutFileImport()
    @Environment(HistoryStore.self) private var history
    @Environment(WorkoutController.self) private var workouts
    @Environment(HealthController.self) private var health
    @Environment(Router.self) private var router
    @Environment(\.services) private var services

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.section) {
                VStack(alignment: .leading, spacing: Space.xl) {
                    StrainGuide(summary: history.summary(for: history.today))
                    startButton
                }
                WatchRecording()
                if health.canAskForMore { MoreHealthData() }
                if let overview { sections(overview) } else if failed {
                    ErrorState(title: "Your workouts could not be loaded", message: "They are still stored on this iPhone.") { attempt += 1 }
                } else { LoadingState() }
            }
            .padding(.horizontal, Space.l).padding(.vertical, Space.s).padding(.bottom, Space.xl)
        }
        .screenBackground()
        .navigationTitle("Train")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "plus") {
                    Button("Log a past workout", systemImage: "square.and.pencil") { sheet = .log }
                    Button("Add workout files", systemImage: "square.and.arrow.down") { picksFiles = true }
                    Button("New template", systemImage: "list.bullet.rectangle") { sheet = .newTemplate }
                }
                .tint(Palette.textPrimary).accessibilityIdentifier("train.more")
            }
            AppToolbar()
        }
        .sheet(item: $sheet, onDismiss: { if opensWorkout { opensWorkout = false; router.showsActiveWorkout = true } }) { content($0) }
        .alert(notice ?? "", isPresented: Binding { notice != nil } set: { if !$0 { notice = nil } }) { Button("OK") {} }
        .fileImporter(isPresented: $picksFiles, allowedContentTypes: WorkoutFileImport.types, allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { router.files += urls }
        }
        .task(id: router.files) { await takeFiles() }
        .reports(files) { router.paths[.train] = [.workout($0)] }
        .task(id: [history.revision, attempt]) { await load() }
        // A workout that was left behind asks once by itself; after that the banner stays.
        .onChange(of: workouts.needsDecision, initial: true) { _, needsDecision in if needsDecision { router.showsActiveWorkout = true } }
        #if DEBUG
        .task { await openStage() }
        #endif
    }

    private var startButton: some View {
        PrimaryActionButton(workouts.isActive ? "Open workout" : "Start workout", symbol: workouts.isActive ? nil : "play.fill") {
            if workouts.isOccupied { router.showsActiveWorkout = true } else { router.sheet = .startWorkout }
        }
        .accessibilityIdentifier("train.start")
    }

    @ViewBuilder private func sections(_ overview: TrainOverview) -> some View {
        templates(overview)
        VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader(title: "Recent") {
                if !overview.recent.isEmpty {
                    NavigationLink("All workouts", value: Route.workoutHistory).buttonStyle(TextActionStyle(alignment: .trailing)).accessibilityIdentifier("train.history")
                }
            }
            if overview.recent.isEmpty {
                EmptyState(symbol: "figure.run", title: "No workouts yet", message: "Start one above, or log something you already did.")
            }
            VStack(spacing: 0) {
                ForEach(overview.recent) { workout in
                    NavigationLink(value: Route.workout(workout.id)) { WorkoutRow(workout: workout, volume: overview.volumes[workout.id]) }.buttonStyle(RowButtonStyle())
                    if workout.id != overview.recent.last?.id { RowDivider() }
                }
            }
        }
        if !overview.muscles.isEmpty { MuscleVolumeSection(rows: overview.muscles) }
        VStack(spacing: 0) {
            NavigationLink(value: Route.records) { LinkRow(title: "Records", detail: "Your best sets, by exercise") }.buttonStyle(RowButtonStyle()).accessibilityIdentifier("train.records")
            RowDivider()
            Button { sheet = .library } label: { LinkRow(title: "Exercises", detail: "Library, cues and your own exercises") }.buttonStyle(RowButtonStyle()).accessibilityIdentifier("train.library")
        }
    }

    private func templates(_ overview: TrainOverview) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            SectionHeader(title: "Templates") {
                Button("New") { sheet = .newTemplate }.buttonStyle(TextActionStyle(alignment: .trailing)).accessibilityLabel("New template")
            }
            if overview.templates.isEmpty {
                Text("Save the exercises you repeat, and start them with one tap.").font(.subheadline).foregroundStyle(Palette.textSecondary)
            }
            VStack(spacing: 0) {
                ForEach(overview.templates) { template in
                    Button { sheet = .template(template) } label: { LinkRow(title: template.name, detail: overview.contents(of: template)) }
                        .buttonStyle(RowButtonStyle()).accessibilityIdentifier("template.\(template.name)")
                    if template.id != overview.templates.last?.id { RowDivider() }
                }
            }
        }
    }

    @ViewBuilder private func content(_ sheet: Sheet) -> some View {
        switch sheet {
        case .template(let template): TemplatePreview(template: template, onStart: start)
        case .newTemplate: TemplateEditor(template: nil)
        case .library: ExercisePicker(mode: .browse)
        case .log: WorkoutEditorView(mode: .log(overview?.recent.first?.activity ?? .strength)) { router.push(.workout($0)) }
        }
    }

    private func start(_ template: WorkoutTemplate) {
        // Closing the sheet leads to the question whether that workout is finished.
        guard !workouts.needsDecision else { opensWorkout = true; sheet = nil; return }
        guard !workouts.isActive else { notice = "Finish the workout in progress first."; sheet = nil; return }
        Task {
            await workouts.start(template: template)
            opensWorkout = true
            sheet = nil
        }
    }

    private func takeFiles() async {
        guard let services, !router.files.isEmpty, !files.isReading else { return }
        let urls = router.files
        // Emptying the list restarts this task, so the reading itself must not depend on it.
        Task {
            await files.run(urls, services: services)
            router.files.removeAll(where: urls.contains)
        }
    }

    private func load() async {
        guard let services else { return }
        do {
            overview = try await TrainOverview.load(database: services.database, now: services.now(), today: history.today, timeline: history.timeline)
            failed = false
        } catch is CancellationError {
        } catch { failed = overview == nil }
    }

    #if DEBUG
    private func openStage() async {
        guard let services, let name = TrainStage.takeSheet() else { return }
        let now = services.now()
        if name == "ski" { await TrainStage.storeSki(in: services.database, now: now) }
        if name == "imported" { try? await services.database.save(workout: TrainStage.imported(now: now)) }
        let workouts = (try? await services.database.workouts(in: DateInterval(start: now.addingTimeInterval(-60 * 86_400), end: now))) ?? []
        switch name {
        case "library": sheet = .library
        case "log": sheet = .log
        case "template": sheet = (try? await services.database.templates())?.first.map(Sheet.template) ?? .newTemplate
        default: if let route = TrainStage.route(among: workouts.reversed()) { router.paths[.train] = [route] }
        }
    }
    #endif
}

/// What the Train tab shows, read in one go away from the main thread.
nonisolated struct TrainOverview: Sendable {
    struct Muscle: Sendable, Identifiable {
        let group: MuscleGroup
        let sets: Double
        let lastWeek: Double
        var id: String { group.id }
    }

    var recent: [Workout] = []
    var volumes: [UUID: Double] = [:]
    var templates: [WorkoutTemplate] = []
    var names: [String: String] = [:]
    var muscles: [Muscle] = []

    @concurrent static func load(database: PulseDatabase, now: Date, today: LocalDay, timeline: TimeZoneTimeline) async throws -> TrainOverview {
        var result = TrainOverview()
        let year = DateInterval(start: now.addingTimeInterval(-365 * 86_400), end: now.addingTimeInterval(86_400))
        result.recent = Array(try await database.workouts(in: year).suffix(4).reversed())
        for workout in result.recent where workout.activity == .strength {
            result.volumes[workout.id] = StrengthMath.volume(sets: try await database.sets(for: workout.id))
        }
        let exercises = try await database.exercises()
        result.names = Dictionary(exercises.map { ($0.id, $0.name) }, uniquingKeysWith: { _, new in new })
        result.templates = try await database.templates().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        let week = today.startOfWeek
        let sets = try await database.countedSets(in: timeline.interval(for: DayRange(week - 7, week + 6)))
        let current = StrengthMath.weeklyVolume(sets: sets, exercises: exercises, weekOf: week, timeline: timeline)
        let last = StrengthMath.weeklyVolume(sets: sets, exercises: exercises, weekOf: week - 7, timeline: timeline)
        result.muscles = MuscleGroup.allCases.compactMap { group in
            let sets = current[group]?.sets ?? 0, before = last[group]?.sets ?? 0
            return sets + before > 0 ? Muscle(group: group, sets: sets, lastWeek: before) : nil
        }
        .sorted { ($0.sets, $0.lastWeek) > ($1.sets, $1.lastWeek) }
        return result
    }

    func contents(of template: WorkoutTemplate) -> String {
        let shown = template.entries.prefix(2).compactMap { names[$0.exerciseID] }
        let rest = template.entries.count - shown.count
        guard !shown.isEmpty else { return "No exercises yet" }
        return shown.joined(separator: ", ") + (rest > 0 ? " and \(rest) more" : "")
    }
}

/// Today's strain on a fixed scale, with the suggested range as a band.
struct StrainGuide: View {
    let summary: DailySummary?

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            if let load = summary?.load.value {
                let lower = Int(load.targetLower.rounded()), upper = Int(load.targetUpper.rounded())
                let score = summary?.strain.value?.score
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .top) { numbers(score, lower, upper) }
                    VStack(alignment: .leading, spacing: Space.m) { numbers(score, lower, upper) }
                }
                GeometryReader { proxy in
                    let width = proxy.size.width
                    ZStack(alignment: .leading) {
                        Capsule().fill(Palette.track).frame(height: 5)
                        Capsule().fill(Palette.strain.opacity(0.35)).frame(width: max(8, width * CGFloat(upper - lower) / 100), height: 12).offset(x: width * CGFloat(lower) / 100)
                        if let score {
                            Capsule().fill(Palette.strain).frame(width: 4, height: 22)
                                .overlay { Capsule().stroke(Palette.background, lineWidth: 1.5).padding(-1) }
                                .offset(x: (width - 4) * min(max(score, 0), 100) / 100)
                        }
                    }
                    .frame(maxHeight: .infinity)
                }
                .frame(height: 24).accessibilityHidden(true)
                Text(phrase(score, lower, upper)).font(.subheadline).foregroundStyle(Palette.textSecondary)
            } else {
                Text("Today's guide").font(.footnote.weight(.medium)).foregroundStyle(Palette.textSecondary)
                Text((summary?.load.reason ?? .noData).explanation(for: .trainingLoad)).font(.subheadline).foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private func numbers(_ score: Double?, _ lower: Int, _ upper: Int) -> some View {
        LabeledMetric("Strain today", value: score.map { "\(Int($0.rounded()))" } ?? "–", style: .largeTitle)
        LabeledMetric("Suggested range", value: "\(lower) to \(upper)", style: .largeTitle)
    }

    private func phrase(_ score: Double?, _ lower: Int, _ upper: Int) -> String {
        guard let score else { return "Based on your recent training and recovery." }
        if score < Double(lower) { return "You have room for a workout today." }
        return score <= Double(upper) ? "You are within today's range." : "You are above today's range. An easy evening helps you recover."
    }
}

/// Working sets per muscle, this week against last week.
private struct MuscleVolumeSection: View {
    let rows: [TrainOverview.Muscle]
    @State private var showsAll = false
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let most = max(rows.map { max($0.sets, $0.lastWeek) }.max() ?? 1, 1)
        VStack(alignment: .leading, spacing: Space.m) {
            SectionHeader("Muscles this week", subtitle: "Working sets. The line marks last week.")
            VStack(spacing: Space.s) {
                ForEach(showsAll ? rows : Array(rows.prefix(6))) { row in line(row, most: most) }
            }
            if rows.count > 6 {
                Button(showsAll ? "Show fewer" : "Show all \(rows.count)") { showsAll.toggle() }
                    .font(.subheadline.weight(.medium)).buttonStyle(TextActionStyle())
            }
        }
        .motionAware(value: showsAll)
    }

    private func line(_ row: TrainOverview.Muscle, most: Double) -> some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: Space.xs)) : AnyLayout(HStackLayout(spacing: Space.m))
        return layout {
            Text(row.group.title).font(.subheadline).foregroundStyle(Palette.textPrimary).frame(minWidth: 96, alignment: .leading)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Palette.track).frame(height: 8)
                    if row.sets > 0 { Capsule().fill(Palette.strain).frame(width: max(8, proxy.size.width * row.sets / most), height: 8) }
                    if row.lastWeek > 0 {
                        Capsule().fill(Palette.textPrimary).frame(width: 2, height: 16).offset(x: (proxy.size.width - 2) * row.lastWeek / most)
                    }
                }
                .frame(maxHeight: .infinity)
            }
            .frame(height: 24)
            Text(row.sets.formatted(.number.precision(.fractionLength(0...1)))).font(.metric(.subheadline)).foregroundStyle(Palette.textPrimary).frame(minWidth: 36, alignment: .trailing)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.group.title)
        .accessibilityValue("\(row.sets.formatted()) sets this week, \(row.lastWeek.formatted()) last week")
    }
}
