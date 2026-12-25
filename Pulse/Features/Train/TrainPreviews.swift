#if DEBUG
import PulseCore
import PulseServices
import SwiftUI

/// Runs a screen on its own demo database, so previews show the same data as the demo.
private struct TrainPreview<Content: View>: View {
    var activity: ActivityType?
    @ViewBuilder let content: (AppServices) -> Content
    @State private var services: AppServices?
    @State private var router = Router()
    @State private var progress = 0.0

    var body: some View {
        Group {
            if let services {
                content(services)
                    .environment(services.history).environment(services.live).environment(services.health).environment(services.workouts)
                    .environment(services.preferences).environment(router)
                    .environment(\.services, services).environment(\.metricFormatter, services.history.formatter)
            } else { LoadingState(title: "Preparing demo data", progress: progress) }
        }
        .task {
            let directory = URL.temporaryDirectory.appending(path: "previews", directoryHint: .isDirectory)
            guard let made = try? AppServices(isDemo: true, directory: directory, preferences: Preferences(defaults: UserDefaults(suiteName: "previews") ?? .standard)),
                  (try? await made.start(progress: { value in Task { @MainActor in progress = value } })) != nil else { return }
            await made.connectDemoSensor()
            if let activity { await made.workouts.start(activity) }
            services = made
        }
    }
}

#Preview("Train") { TrainPreview { _ in NavigationStack { TrainView() } } }
#Preview("Start") { TrainPreview { _ in StartWorkoutView() } }
#Preview("Run") { TrainPreview(activity: .outdoorRun) { _ in ActiveWorkoutView() } }
#Preview("Strength") { TrainPreview(activity: .strength) { _ in ActiveWorkoutView() } }
#Preview("History") { TrainPreview { _ in NavigationStack { WorkoutHistoryView() } } }
#Preview("Exercise") { TrainPreview { _ in NavigationStack { ExerciseDetailView(id: "bench-press") } } }
#Preview("Records") { TrainPreview { _ in NavigationStack { RecordsView() } } }
#endif
