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
    @Environment(WorkoutController.self) private var workouts
    @Environment(HistoryStore.self) private var history
    @Environment(LiveMonitor.self) private var live
    @Environment(Router.self) private var router
    @Environment(\.services) private var services
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Group {
                if workouts.isActive || workouts.unfinished != nil { alreadyRunning } else { choices }
            }
            .screenBackground()
            .navigationTitle("Start").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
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
            TextField("Name, for example Climbing", text: $name)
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
                    sensor
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: Space.s), count: typeSize.isAccessibilitySize ? 1 : 2), spacing: Space.s) {
                        ForEach(ActivityType.startOrder) { tile($0) }
                    }
                }
                if !templates.isEmpty {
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
        .disabled(isStarting)
    }

    private var sensor: some View {
        Group {
            if let rate = live.heartRate { Text("Heart rate is live at \(Int(rate.rounded())) bpm.") }
            else if live.snapshot.device != nil { Text("Your sensor is not sending readings. You can start without it.") }
            else { Text("No heart rate sensor connected. You can start without one.") }
        }
        .font(.subheadline.monospacedDigit()).foregroundStyle(Palette.textSecondary)
    }

    private func tile(_ activity: ActivityType) -> some View {
        Button { choose(activity) } label: {
            HStack(spacing: Space.m) {
                Image(systemName: activity.symbolName).font(.title3.weight(.medium)).foregroundStyle(Palette.strain).dynamicTypeSize(...DynamicTypeSize.xxLarge).frame(width: 30).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 0) {
                    Text(activity.title).font(.body.weight(.medium)).foregroundStyle(Palette.textPrimary).multilineTextAlignment(.leading)
                    if !activity.supportsLiveTracking { Text("Log afterwards").font(.caption).foregroundStyle(Palette.textSecondary) }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Space.m).frame(maxWidth: .infinity, minHeight: 60)
            .background(Palette.surface, in: .rect(cornerRadius: Radius.control, style: .continuous)).contentShape(.rect)
        }
        .buttonStyle(RowButtonStyle())
        .accessibilityHint(activity.supportsLiveTracking ? "Starts right away" : "Opens the form to log it")
        .accessibilityIdentifier("start.\(activity.rawValue)")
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
