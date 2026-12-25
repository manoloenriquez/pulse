import PulseCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Preferences.self) private var preferences
    @Environment(Router.self) private var router
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Palette.background.ignoresSafeArea()
            content
        }
        .preferredColorScheme(preferences.appearance.colorScheme)
        .tint(Palette.recovery)
        .appLock(preferences)
        .alert(model.notice?.title ?? "", isPresented: Binding { model.notice != nil } set: { if !$0 { model.notice = nil } }) { Button("OK") {} } message: { Text(model.notice?.text ?? "") }
        .onOpenURL { url in
            if url.isFileURL { router.open(file: url) } else if let link = DeepLink(url) { router.open(link) }
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .active: Task { await model.becameActive() }
            case .background: model.enteredBackground()
            default: break
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.significantTimeChangeNotification)) { _ in
            Task { await model.becameActive() }
        }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .launching:
            Color.clear
        case .preparingDemo(let progress):
            LoadingState(title: "Preparing demo data", progress: progress).padding(Space.xl)
        case .failed(let message):
            ErrorState(title: "Something went wrong", message: message) { model.retry() }.padding(Space.xl)
        case .onboarding:
            if let services = model.services { OnboardingView().services(services) }
        case .ready:
            if let services = model.services {
                MainTabs().services(services).task(id: [services.history.todayEnds.timeIntervalSince1970, Double(model.clockChecks)]) { await model.followDay(services.history) }
            }
        }
    }
}

private extension View {
    /// Injects one object graph. The identity makes SwiftUI rebuild everything when the graph is replaced.
    func services(_ services: AppServices) -> some View {
        environment(services.history)
            .environment(services.live)
            .environment(services.health)
            .environment(services.workouts)
            .environment(\.services, services)
            .environment(\.metricFormatter, services.history.formatter)
            .id(ObjectIdentifier(services))
    }
}

extension EnvironmentValues {
    /// Always present below `RootView`; `nil` only in previews.
    @Entry var services: AppServices?
}

struct MainTabs: View {
    @Environment(Router.self) private var router
    @Environment(WorkoutController.self) private var workouts

    var body: some View {
        @Bindable var router = router
        TabView(selection: $router.tab) {
            ForEach(AppTab.allCases, id: \.self) { tab in
                Tab(tab.title, systemImage: tab.symbol, value: tab) {
                    NavigationStack(path: Binding(get: { router.path(for: tab) }, set: { router.paths[tab] = $0 })) {
                        root(tab).modifier(StatusLabels())
                            .safeAreaInset(edge: .bottom, spacing: 0) { WorkoutBanner() }
                            .navigationDestination(for: Route.self) { destination($0).modifier(StatusLabels()) }
                    }
                }
            }
        }
        .sheet(item: $router.sheet) { sheet($0) }
        .fullScreenCover(isPresented: $router.showsActiveWorkout) { ActiveWorkoutView() }
    }

    @ViewBuilder private func root(_ tab: AppTab) -> some View {
        switch tab {
        case .today: TodayView()
        case .health: HealthView()
        case .train: TrainView()
        case .trends: TrendsView()
        case .journal: JournalView()
        }
    }

    @ViewBuilder private func destination(_ route: Route) -> some View {
        switch route {
        case .metric(let metric, let day): MetricDestination(metric: metric, day: day)
        case .workout(let id): WorkoutDetailView(id: id)
        case .exercise(let id): ExerciseDetailView(id: id)
        case .insights: InsightsView()
        case .report(let period): ReportView(period: period)
        case .workoutHistory: WorkoutHistoryView()
        case .records: RecordsView()
        }
    }

    @ViewBuilder private func sheet(_ sheet: AppSheet) -> some View {
        switch sheet {
        case .settings: SettingsView()
        case .device: DeviceView()
        case .startWorkout: StartWorkoutView()
        case .journal(let day): JournalEntrySheet(day: day)
        case .logSleep(let day): SleepEditorView(day: day)
        case .customizeToday: CustomizeTodayView()
        case .morningHRV: MorningHRVView()
        }
    }
}

/// What has to be known on every main screen.
private struct StatusLabels: ViewModifier {
    @Environment(\.services) private var services
    @Environment(LiveMonitor.self) private var live

    func body(content: Content) -> some View {
        content.safeAreaInset(edge: .top, spacing: 0) {
            VStack(spacing: 0) {
                if services?.isDemo == true { DemoBanner() }
                if !live.isSaving { StorageBanner() }
            }
        }
    }
}

private struct StorageBanner: View {
    var body: some View {
        Label("New readings are not being saved. Check the free space on your iPhone.", systemImage: "externaldrive.badge.exclamationmark")
            .font(.footnote.weight(.medium)).foregroundStyle(Palette.textPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Space.l).padding(.vertical, Space.s)
            .background(Palette.background, ignoresSafeAreaEdges: [])
    }
}

/// Always visible on the main screens while the demo runs, so sample data is never mistaken for a measurement.
private struct DemoBanner: View {
    @Environment(AppModel.self) private var model
    @State private var isLeaving = false

    var body: some View {
        HStack {
            ViewThatFits(in: .horizontal) {
                Text("Demo. These numbers are simulated.")
                Text("Demo, simulated data")
                Text("Demo data")
            }
            .font(.footnote.weight(.medium)).foregroundStyle(Palette.textPrimary).lineLimit(1)
            Spacer()
            Button("Leave") { isLeaving = true }.font(.footnote.weight(.semibold)).buttonStyle(TextActionStyle(alignment: .trailing))
                .accessibilityLabel("Leave demo")
        }
        .padding(.horizontal, Space.l)
        .background(Palette.background, ignoresSafeAreaEdges: [])
        .accessibilityIdentifier("demo.banner")
        .confirmationDialog("Leave the demo?", isPresented: $isLeaving, titleVisibility: .visible) {
            Button("Use my own data") { Task { await model.setDemo(false) } }
        } message: { Text("Your own data is kept separately. You can return to the demo from Settings.") }
    }
}
