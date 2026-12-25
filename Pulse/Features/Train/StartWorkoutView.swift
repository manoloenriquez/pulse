import PulseCore
import PulseDevices
import PulseStore
import SwiftUI

/// Every activity one tap away. Nothing has to be set up first.
struct StartWorkoutView: View {
    @State private var templates: [WorkoutTemplate] = []
    @State private var opensWorkout = false
    @State private var isStarting = false
    @State private var namesCustom = false
    @State private var name = ""
    @State private var logged: ActivityType?
    @State private var search = ""
    @State private var usual = ActivityType.popular
    @Environment(WorkoutController.self) private var workouts
    @Environment(HistoryStore.self) private var history
    @Environment(LiveMonitor.self) private var live
    @Environment(WatchLink.self) private var watch
    @Environment(Preferences.self) private var preferences
    @Environment(Router.self) private var router
    @Environment(\.services) private var services
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if workouts.isOccupied { alreadyRunning } else { choices }
            }
            .screenBackground()
            .navigationTitle("Start").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .task { await loadUsual() }
        .task { templates = (try? await services?.database.templates())?.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending } ?? [] }
        // Two presentations cannot overlap, so the workout opens once this sheet is gone.
        .onDisappear { if opensWorkout { router.showsActiveWorkout = true } }
        .sheet(item: $logged) { activity in
            WorkoutEditorView(mode: .log(activity)) { id in
                router.tab = .train
                router.paths[.train] = [.workout(id)]
                dismiss()
            }
        }
        .alert("What are you doing?", isPresented: $namesCustom) {
            TextField("Name, for example Fencing", text: $name)
            Button("Start") { begin(.custom, title: name) }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var alreadyRunning: some View {
        VStack {
            EmptyState(symbol: "stopwatch", title: "A workout is in progress", message: "Finish or discard it before you start another one.", actionTitle: "Open workout") {
                opensWorkout = true
                dismiss()
            }
        }
        .padding(Space.xl).frame(maxHeight: .infinity)
    }

    private var choices: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Space.xxl) {
                VStack(alignment: .leading, spacing: Space.m) {
                    if search.isEmpty {
                        sensor
                        tiles(usual, prefix: "start.usual")
                    } else {
                        let found = ActivityType.allCases.filter { $0 != .custom && $0.matches(search) }
                        tiles(found + [.custom])
                        if found.isEmpty { Text("Nothing by that name. Custom records time and heart rate under a name you choose.").font(.subheadline).foregroundStyle(Palette.textSecondary) }
                    }
                }
                if search.isEmpty {
                    ForEach(ActivityType.groups, id: \.group) { group, activities in
                        VStack(alignment: .leading, spacing: Space.s) {
                            SectionHeader(group.title)
                            tiles(activities)
                        }
                    }
                }
                if search.isEmpty, !templates.isEmpty {
                    VStack(alignment: .leading, spacing: Space.xs) {
                        SectionHeader("Strength templates")
                        ForEach(templates) { template in
                            Button { start(template) } label: { LinkRow(title: template.name, detail: template.entries.count == 1 ? "1 exercise" : "\(template.entries.count) exercises") }
                                .buttonStyle(RowButtonStyle()).accessibilityIdentifier("start.template.\(template.name)")
                            if template.id != templates.last?.id { RowDivider() }
                        }
                    }
                }
                Button("Log a past workout") { logged = .strength }.buttonStyle(SecondaryButtonStyle()).accessibilityIdentifier("start.log")
            }
            .padding(Space.l)
        }
        .scrollDismissesKeyboard(.immediately)
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Find an activity")
        .disabled(isStarting)
    }

    private func tiles(_ activities: [ActivityType], prefix: String = "start") -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.s), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: Space.s) {
            ForEach(activities) { tile($0, prefix: prefix) }
        }
    }

    /// What this person does most, most often first. Popular activities fill the rest.
    private func loadUsual() async {
        guard let services else { return }
        let span = DateInterval(start: services.now().addingTimeInterval(-120 * 86_400), end: services.now())
        guard let workouts = try? await services.database.workouts(in: span) else { return }
        let counts = Dictionary(grouping: workouts.map(\.activity).filter { $0 != .custom }, by: \.self).mapValues(\.count)
        let own = counts.sorted { ($0.value, $1.key.rawValue) > ($1.value, $0.key.rawValue) }.map(\.key)
        usual = Array((own + ActivityType.popular.filter { !own.contains($0) }).prefix(6))
    }

    private var usesWatch: Bool { watch.isAvailable && preferences.usesAppleWatch && services?.isDemo == false }

    private var sensor: some View {
        VStack(alignment: .leading, spacing: Space.s) {
            if let rate = live.heartRate { Text("Heart rate is live at \(Int(rate.rounded())) bpm.") }
            else if live.snapshot.device != nil { Text("Your sensor is not sending readings. You can start without it.") }
            else if usesWatch { Text("Pulse opens on your Apple Watch and sends its heart rate.") }
            else { Text("No heart rate sensor connected. You can start without one.") }
            if watch.isAvailable, live.heartRate == nil, services?.isDemo == false {
                @Bindable var preferences = preferences
                Toggle("Use Apple Watch", isOn: $preferences.usesAppleWatch).foregroundStyle(Palette.textPrimary).accessibilityIdentifier("start.watch")
            }
        }
        .font(.subheadline.monospacedDigit()).foregroundStyle(Palette.textSecondary)
    }

    private func tile(_ activity: ActivityType, prefix: String) -> some View {
        Button { choose(activity) } label: {
            HStack(spacing: Space.m) {
                Image(systemName: activity.symbolName).font(.title3.weight(.medium)).foregroundStyle(Palette.strain).dynamicTypeSize(...DynamicTypeSize.xxLarge).frame(width: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(activity.title).font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.leading)
                    if !activity.supportsLiveTracking { Text("Log afterwards").font(.caption).foregroundStyle(Palette.textSecondary) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.m).padding(.vertical, Space.s).frame(maxWidth: .infinity, minHeight: 60)
            .background(Palette.surface, in: .rect(cornerRadius: Radius.control, style: .continuous)).contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityHint(activity.supportsLiveTracking ? "Starts right away" : "Opens the form to log it")
        .accessibilityIdentifier("\(prefix).\(activity.rawValue)")
    }

    private func choose(_ activity: ActivityType) {
        if !activity.supportsLiveTracking { logged = activity } else if activity == .custom { namesCustom = true } else { begin(activity) }
    }

    private func begin(_ activity: ActivityType, title: String = "") {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        run { await workouts.start(activity, title: title.isEmpty ? nil : title) }
    }

    private func start(_ template: WorkoutTemplate) { run { await workouts.start(template: template) } }

    private func run(_ start: @escaping () async -> Void) {
        guard !isStarting else { return }
        isStarting = true
        Task {
            await start()
            opensWorkout = true
            dismiss()
        }
    }
}
