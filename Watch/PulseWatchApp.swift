import HealthKit
import PulseCore
import SwiftUI
import WatchKit

@main
struct PulseWatchApp: App {
    @WKApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup {
            WatchRootView().environment(delegate.workout).tint(Palette.recovery)
        }
    }
}

final class AppDelegate: NSObject, WKApplicationDelegate {
    let workout = WatchWorkout()

    func applicationDidFinishLaunching() { workout.activate() }

    /// The user started a workout on the iPhone.
    func handle(_ configuration: HKWorkoutConfiguration) {
        Task { await workout.start(configuration.activity, isRequestedByPhone: true) }
    }

    /// The app was closed or crashed while a workout ran. The system kept its session.
    func handleActiveWorkoutRecovery() {
        Task { await workout.recover() }
    }
}

struct WatchRootView: View {
    @Environment(WatchWorkout.self) private var workout

    var body: some View {
        switch workout.phase {
        case .idle: WatchStartView()
        case .preparing: ProgressView("Getting ready")
        case .active: WatchLiveView()
        case .saving: ProgressView("Saving")
        case .finished(let summary): WatchSummaryView(summary: summary)
        case .failed(let message):
            ScrollView {
                VStack(spacing: 12) {
                    Text(message).font(.footnote).multilineTextAlignment(.center)
                    Button("OK") { workout.close() }
                }
            }
        }
    }
}
